{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}
module ImportResolutionSpec (spec) where

import Control.Monad (forM_)
import Data.Functor.Identity (Identity (..))
import Test.Hspec
import Data.Text (Text)
import qualified Data.Text as Text
import L4.API.CheckedSource (CheckedSource(check), checkedOnce, newLastChecked)
import L4.API.VirtualFS
import L4.Import.Resolution (typecheckWithDependencies)
import L4.TypeCheck (prettyCheckErrorWithContext)
import L4.TypeCheck.Types (CheckResult(errors, environment, program), CheckErrorWithContext(..), CheckError(OutOfScopeError))
import L4.Annotation (HasSrcRange(rangeOf))
import L4.Parser.SrcSpan (SrcRange(..), SrcPos(..))
import L4.Syntax (rawName, rawNameToText)
import qualified Data.Map.Strict as Map
import qualified Data.ByteString as BS
import Data.Text.Encoding (decodeUtf8)
import System.Directory (doesFileExist, listDirectory)
import System.FilePath ((</>), takeBaseName, takeExtension)

spec :: Spec
spec = describe "Import Resolution" $ do
  describe "Embedded Libraries" $ do
    it "has embedded libraries" $ do
      Map.size embeddedLibraries `shouldSatisfy` (> 0)
    
    it "includes prelude" $ do
      lookupEmbeddedLibrary "prelude" `shouldSatisfy` \case
        Just _ -> True
        Nothing -> False
    
    it "includes math" $ do
      lookupEmbeddedLibrary "math" `shouldSatisfy` \case
        Just _ -> True
        Nothing -> False

    -- L4.API.EmbeddedLibraries embeds the libraries it names, not whatever the
    -- folder holds, because a build that reuses an earlier dist-newstyle does
    -- not notice a new file in the folder. A file added without its name would
    -- be missing from the binary while every suite that sets JL4_LIBRARY_PATH
    -- still passes; this test fails instead. A name with no file fails the
    -- build.
    it "embeds exactly the library files in jl4-core/libraries (add a new file's name in L4.API.EmbeddedLibraries)" $ do
      (_, files) <- libraryFiles
      let onDisk = map (Text.pack . takeBaseName) files
      [n | n <- onDisk, Map.notMember n embeddedLibraries] `shouldBe` []
      [n | n <- Map.keys embeddedLibraries, n `notElem` onDisk] `shouldBe` []

    -- An edited library is embedded again by the next cabal build only because
    -- jl4-core.cabal lists the files under extra-source-files. Every other
    -- suite that sets JL4_LIBRARY_PATH would pass on a stale copy, so this one
    -- compares the text, line endings aside.
    it "embeds each library's current text (jl4-core.cabal lists them under extra-source-files)" $ do
      (dir, files) <- libraryFiles
      let norm = Text.replace "\r\n" "\n"
      stale <- concat <$> traverse
        (\f -> do
          onDisk <- decodeUtf8 <$> BS.readFile (dir </> f)
          let n = Text.pack (takeBaseName f)
          pure [n | Just embedded <- [Map.lookup n embeddedLibraries], norm embedded /= norm onDisk])
        files
      stale `shouldBe` []

  describe "Type checking without imports" $ do
    it "type-checks a simple declaration" $ do
      let result = checkWithImports emptyVFS "DECLARE x IS A NUMBER"
      case result of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r -> r.tcdSuccess `shouldBe` True

  describe "Type checking with imports" $ do
    it "resolves prelude import" $ do
      let result = checkWithImports emptyVFS "IMPORT prelude\nDECLARE x IS A NUMBER"
      case result of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r -> do
          r.tcdSuccess `shouldBe` True
          length r.tcdResolvedImports `shouldBe` 1

    it "uses functions from prelude" $ do
      let source :: Text
          source = Text.unlines
            [ "IMPORT prelude"
            , ""
            , "GIVEN xs IS A LIST OF NUMBER"
            , "GIVETH A NUMBER"
            , "total xs MEANS sum xs"
            ]
      let result = checkWithImports emptyVFS source
      case result of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r -> r.tcdSuccess `shouldBe` True

    it "resolves transitive imports (math -> prelude)" $ do
      let source :: Text
          source = Text.unlines
            [ "IMPORT math"
            , ""
            , "DECIDE x IS exp 1"
            ]
      let result = checkWithImports emptyVFS source
      case result of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r -> do
          r.tcdSuccess `shouldBe` True
          -- Should have resolved both math and prelude
          length r.tcdResolvedImports `shouldSatisfy` (>= 2)

    it "resolves diamond imports (currency -> jurisdiction, prelude; jurisdiction -> prelude)" $ do
      let source :: Text
          source = Text.unlines
            [ "IMPORT currency"
            , ""
            , "DECIDE x IS 42"
            ]
      let result = checkWithImports emptyVFS source
      case result of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r -> do
          r.tcdSuccess `shouldBe` True
          -- Should have resolved currency, jurisdiction, prelude (no duplicates)
          length r.tcdResolvedImports `shouldSatisfy` (>= 3)

    it "type-checks BOTH siblings of a diamond against the shared bottom (smucclaw/l4-ide#904)" $ do
      -- A -> {left, right} -> bottom, where the SECOND sibling (right) also uses
      -- a binding from bottom. Once left has resolved bottom, a name-only
      -- "already resolved, skip" starves right's dependency environment: right
      -- is checked blind, `bottomVal` goes out of scope, and that degradation is
      -- swallowed (only the main module's errors surface in tcdErrors). The fix
      -- threads bottom's resolved record into right, so we assert every resolved
      -- import type-checked clean -- not just that the main module succeeded.
      let vfs = vfsFromList
            [ ("diamond_bottom", "DECIDE bottomVal IS 7")
            , ("diamond_left",   "IMPORT diamond_bottom\nDECIDE leftVal IS bottomVal")
            , ("diamond_right",  "IMPORT diamond_bottom\nDECIDE rightVal IS bottomVal")
            ]
      let source :: Text
          source = Text.unlines
            [ "IMPORT diamond_left"
            , "IMPORT diamond_right"
            , "DECIDE mainVal IS leftVal + rightVal"
            ]
      case checkWithImports vfs source of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r -> do
          r.tcdSuccess `shouldBe` True
          -- Neither sibling (nor the bottom) may carry type-check errors.
          let degraded = [ ri.riModuleName
                         | ri <- r.tcdResolvedImports
                         , not (null ri.riTypeChecked.errors)
                         ]
          degraded `shouldBe` []
          -- bottom is shared, so it appears exactly once: left, right, bottom.
          length r.tcdResolvedImports `shouldBe` 3

  -- "L4.API.VirtualFS" checks each embedded library once and shares it, and
  -- "L4.API.CheckedSource" can keep the last check. Neither may show in an
  -- answer.
  describe "Shared checks" $ do
    let lookupLibrary = Identity . lookupEmbeddedLibrary
        afresh source = runIdentity (typecheckWithDependencies lookupLibrary (moduleNameToProjectUri "main") source)
        importing = Text.unlines . map (\n -> "IMPORT `" <> n <> "`")
        -- what a file sees of its imports, and what the editor shows of them
        seen = fmap \r ->
          ( r.tcdEnvironment
          , r.tcdEntityInfo
          , map prettyCheckErrorWithContext r.tcdErrors
          , [ (ri.riModuleName, ri.riTypeChecked.environment, ri.riZonkedEntityInfo, ri.riTypeChecked.program)
            | ri <- r.tcdResolvedImports ]
          )
        sameAsAfresh source = (seen (checkWithImports emptyVFS source) == seen (afresh source)) `shouldBe` True

    forM_ embeddedLibraryNames \name ->
      it ("a file importing " <> Text.unpack name <> " sees what it would see were the library checked for it alone") $
        sameAsAfresh (importing [name])

    it "the libraries a file imports before one do not change it" $ do
      sameAsAfresh (importing ["daydate", "datetime", "prelude"])
      sameAsAfresh (importing ["legal-persons", "currency", "jurisdiction", "holdings"])
      sameAsAfresh (importing ["actus-schedule", "actus-core", "actus"])

    it "a project file that has a library's name does not replace the library" $ do
      let vfs = vfsFromList [("math", "DECIDE `not a library` IS 1")]
          source = importing ["math"] <> "DECIDE x IS exp 1\n"
      fmap (.tcdSuccess) (checkWithImports vfs source) `shouldBe` Right True

    it "the last check kept gives each text its own answer, whatever was asked before" $ do
      memo <- newLastChecked
      let good = "DECIDE x IS 42\n"
          bad = "DECIDE x IS `no such thing`\n"
          succeeds source = either (const False) (.tcdSuccess) . (.check) <$> checkedOnce memo source
      traverse succeeds [good, bad, good, good, bad] `shouldReturn` [True, False, True, True, False]

  describe "VFS lookup" $ do
    it "finds files in VFS" $ do
      let vfs = vfsFromList [("helper", "DECLARE y IS A NUMBER")]
      vfsLookup "helper" vfs `shouldSatisfy` \case
        Just _ -> True
        Nothing -> False

    it "resolves imports from VFS" $ do
      let vfs = vfsFromList [("helper", "DECLARE y IS A NUMBER")]
      let source = "IMPORT helper\nDECLARE x IS A NUMBER"
      let result = checkWithImports vfs source
      case result of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r -> do
          r.tcdSuccess `shouldBe` True
          length r.tcdResolvedImports `shouldBe` 1

  -- A parser that knows some mixfix rules' forms takes only their words as
  -- keywords. So a module is parsed with the forms of its imports' rules as
  -- well as its own, as the language server parses it, or a call to an
  -- imported rule would not parse once the module has a rule of its own.
  describe "Mixfix calls to imported rules" $ do
    let claims = Text.unlines
          [ "IMPORT daydate"
          , ""
          , "§ `Claims`"
          , ""
          , "DECLARE Claim HAS filed IS A DATE"
          , ""
          , "GIVEN claim IS A Claim, deadline IS A DATE"
          , "GIVETH A BOOLEAN"
          , "claim `was filed by` deadline MEANS claim's filed `is before` (Date 31 12 2024) AND claim's filed `is before` deadline"
          ]
    it "parse in a module with rules of its own" $ do
      case checkWithImports emptyVFS claims of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r -> r.tcdSuccess `shouldBe` True

    it "parse in an imported module with rules of its own" $ do
      let vfs = vfsFromList [("claims", claims)]
          source = "IMPORT claims\nIMPORT daydate\n\n#EVAL (Claim WITH filed IS Date 1 6 2024) `was filed by` (Date 1 1 2025)\n"
      case checkWithImports vfs source of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r -> r.tcdSuccess `shouldBe` True

  -- An IMPORT under a § heading brings what it imports into that section and
  -- the sections under it, not into the rest of the file, and not into the
  -- files that import this one. A rule written in the section is used
  -- anywhere, as any rule is.
  describe "Imports under a § heading" $ do
    let helper = vfsFromList
          [ ("helper", "GIVEN n IS A NUMBER\nGIVETH A NUMBER\n`twice` n MEANS n TIMES 2\n") ]
        unknownNames source = case checkWithImports helper source of
          Left errs -> Left errs
          Right r -> Right
            [ (rawNameToText (rawName n), (\ range -> range.start.line) <$> rangeOf n)
            | MkCheckErrorWithContext{kind = OutOfScopeError n _ _} <- r.tcdErrors
            ]
    it "are in scope in the section and the sections under it" $ do
      let source = Text.unlines
            [ "§ `Part A`"
            , "IMPORT helper"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`four times` n MEANS `twice` (`twice` n)"
            , "#EVAL `twice` 1"
            , "§§ `Part A, more`"
            , "#EVAL `twice` 2"
            , "§ `Part B`"
            , "#EVAL `four times` 3"
            ]
      unknownNames source `shouldBe` Right []

    it "are not in scope above the heading or in a section beside it" $ do
      let source = Text.unlines
            [ "#EVAL `twice` 1"
            , "§ `Part A`"
            , "IMPORT helper"
            , "#EVAL `twice` 2"
            , "§ `Part B`"
            , "#EVAL `twice` 3"
            , "§§ `Part B, more`"
            , "#EVAL `twice` 4"
            ]
      fmap (map fst) (unknownNames source) `shouldBe` Right ["twice", "twice", "twice"]
      fmap (map snd) (unknownNames source) `shouldBe` Right [Just 1, Just 6, Just 8]

    it "do not reach the files that import this one" $ do
      let vfs = vfsFromList
            [ ("helper", "GIVEN n IS A NUMBER\nGIVETH A NUMBER\n`twice` n MEANS n TIMES 2\n")
            , ("parts", "§ `Part A`\nIMPORT helper\nGIVEN n IS A NUMBER\nGIVETH A NUMBER\n`four times` n MEANS `twice` (`twice` n)\n")
            ]
          source = "IMPORT parts\n#EVAL `four times` 1\n#EVAL `twice` 1\n"
      case checkWithImports vfs source of
        Left errs -> fail $ "Type check failed: " ++ show errs
        Right r ->
          [ rawNameToText (rawName n) | MkCheckErrorWithContext{kind = OutOfScopeError n _ _} <- r.tcdErrors ]
            `shouldBe` ["twice"]

  describe "Error handling" $ do
    it "reports missing module errors" $ do
      let result = checkWithImports emptyVFS "IMPORT nonexistent\nDECLARE x IS A NUMBER"
      case result of
        Left errs -> errs `shouldSatisfy` \es -> any (Text.isInfixOf "not found") es
        Right _ -> fail "Expected an error for missing module"

    -- smucclaw/l4-ide#1080. This resolver always compared names exactly; what
    -- it lacked was the hint. Pure (no disk), so the same on every OS.
    it "names the stdlib spelling when only the capitals differ" $
      importErrors emptyVFS "IMPORT dayDate\nDECLARE x IS A NUMBER" `shouldBe`
        [ "Module not found: dayDate (searched: embedded libraries, project VFS)\n\
          \Capital letters count in a module name: `dayDate` and `daydate` are different names. Did you mean `daydate`?" ]

    it "names a project file's spelling when only the capitals differ" $ do
      let vfs = vfsFromList [("helper", "DECLARE y IS A NUMBER")]
      importErrors vfs "IMPORT Helper\nDECLARE x IS A NUMBER" `shouldSatisfy` any ("Did you mean `helper`?" `Text.isInfixOf`)

    it "reads a project file's name without its .l4" $ do
      let vfs = vfsFromList [("helper.l4", "DECLARE y IS A NUMBER")]
      importErrors vfs "IMPORT HELPER\nDECLARE x IS A NUMBER" `shouldSatisfy` any ("Did you mean `helper`?" `Text.isInfixOf`)

    -- A file `rates.L4` that no IMPORT reaches: named, with what to do.
    it "names a file whose ending is capitalised and says to rename it" $ do
      let vfs = vfsFromList [("rates.L4", "DECLARE y IS A NUMBER")]
      importErrors vfs "IMPORT rates\nDECLARE x IS A NUMBER" `shouldBe`
        [ "Module not found: rates (searched: embedded libraries, project VFS)\n\
          \`IMPORT rates` cannot use `rates.L4`, because a module's file name must end in `.l4`, in small letters. To use that file, rename it to `rates.l4`." ]

    -- Two files, each with its own fault, give two lines: the capitals line
    -- first, then the line for the ending, whatever order the files are in.
    it "gives the line for wrong capitals and then the line for a wrong ending" $
      forM_ [[("RATES", "DECLARE y IS A NUMBER"), ("rates.L4", "DECLARE z IS A NUMBER")]
            , [("rates.L4", "DECLARE z IS A NUMBER"), ("RATES", "DECLARE y IS A NUMBER")]] $ \ files ->
        importErrors (vfsFromList files) "IMPORT rates\nDECLARE x IS A NUMBER" `shouldBe`
          [ "Module not found: rates (searched: embedded libraries, project VFS)\n\
            \Capital letters count in a module name: `rates` and `RATES` are different names. Did you mean `RATES`?\n\
            \`IMPORT rates` cannot use `rates.L4`, because a module's file name must end in `.l4`, in small letters. To use that file, rename it to `rates.l4`." ]

    it "adds nothing when no module is that close" $
      importErrors emptyVFS "IMPORT nonexistent\nDECLARE x IS A NUMBER" `shouldBe`
        ["Module not found: nonexistent (searched: embedded libraries, project VFS)"]

    -- A module is never offered as a spelling of its own IMPORT, which would
    -- make it import itself; it is told what is true instead.
    it "tells the module being checked that it cannot import itself" $ do
      let vfs = vfsFromList [("Foo", "DECLARE y IS A NUMBER")]
      either id (const ["(no import error)"]) (checkWithImportsAndUri vfs "Foo" "IMPORT foo\nDECLARE x IS A NUMBER")
        `shouldBe` ["Module not found: foo (searched: embedded libraries, project VFS)\n\
          \`foo` differs from `Foo`, the name of this file's own module, only in its capitals. If you meant this file, remove the IMPORT: a module cannot import itself, and a file's own definitions need no IMPORT."]

    -- The same shape one IMPORT down gets no line: the error does not say
    -- which module wrote the IMPORT, so "this file" would be wrong.
    it "does not offer a project file as a spelling of its own IMPORT" $ do
      let vfs = vfsFromList [("Bar", "IMPORT bar\nDECLARE y IS A NUMBER")]
      importErrors vfs "IMPORT Bar\nDECLARE x IS A NUMBER" `shouldBe`
        ["Module not found: bar (searched: embedded libraries, project VFS)"]
  where
    -- The resolver's errors, or one marker line when it checked the file.
    importErrors vfs src = either id (const ["(no import error)"]) (checkWithImports vfs src)

-- | The library folder, from the package directory (cabal test) or the
-- repository root, and the .l4 files in it.
libraryFiles :: IO (FilePath, [FilePath])
libraryFiles = do
  inPackage <- doesFileExist ("libraries" </> "prelude.l4")
  let dir = if inPackage then "libraries" else "jl4-core" </> "libraries"
  files <- filter ((== ".l4") . takeExtension) <$> listDirectory dir
  pure (dir, files)
