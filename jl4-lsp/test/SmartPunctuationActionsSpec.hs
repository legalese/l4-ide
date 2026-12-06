{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE PatternSynonyms #-}

-- | The smart-punctuation quick fixes in "LSP.L4.Actions"
-- (L4.SmartPunctuation / DUMBWAITER): the confusable-did-you-mean helper,
-- the whole-document straighten action, the per-diagnostic lexer fixes, and
-- the NBSP lint's fix. All four are pure edit computations — testable
-- without an IDE — except the did-you-mean helper's END-TO-END wiring,
-- which (in the style of "OutOfScopeGivenFixSpec") runs the real pipeline
-- so at least one case proves 'inScopeRawNamesAt' and 'rangeOf' agree with
-- what the checker actually produces.
module SmartPunctuationActionsSpec (spec) where

import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (listToMaybe)
import qualified Data.Text as T
import qualified Data.Text.IO as T
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory)
import System.FilePath ((</>))

import Language.LSP.Protocol.Types
  ( Diagnostic (..)
  , DiagnosticSeverity (..)
  , NormalizedUri
  , Position (..)
  , Range (..)
  , TextEdit (..)
  , Uri (..)
  , normalizedFilePathToUri
  , toNormalizedUri
  )

import L4.Annotation (rangeOf)
import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.Lexer (PError (code), execLexer, straightenDocument)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Syntax (Name, Resolved, Type' (..), rawName, rawNameToText)
import L4.TracePolicy (lspDefaultPolicy)
import L4.TypeCheck (CheckError (..), CheckErrorWithContext (..))
import qualified LSP.Core.Shake as Shake
import LSP.Core.Types.Diagnostics (FileDiagnostic (..))
import LSP.L4.Actions
  ( QuickFix (..)
  , confusableDidYouMean
  , confusableDidYouMeanFix
  , inScopeRawNamesAt
  , lexErrorQuickFixes
  , nbspQuickFix
  , straightenDocumentQuickFix
  )
import LSP.L4.Oneshot (oneshotL4ActionAndDiagnostics, oneshotL4ActionAndErrors)
import LSP.L4.Rules (GetLexTokens (..), TypeCheckResult (..), pattern TypeCheck, srcRangeToLspRange)

import Test.Hspec

specUri :: NormalizedUri
specUri = toNormalizedUri (Uri "file:///smart-punctuation-actions-spec")

spec :: Spec
spec = do
  describe "confusableDidYouMean (pure)" $ do
    it "matches an in-scope name that differs only by a curly apostrophe" $
      confusableDidYouMean ["don't panic", "something else"] "don\x2019t panic"
        `shouldBe` Just "don't panic"

    it "is direction-symmetric: the IN-SCOPE side may carry the curly character instead" $
      confusableDidYouMean ["don\x2019t panic", "something else"] "don't panic"
        `shouldBe` Just "don\x2019t panic"

    it "finds nothing when no in-scope name straightens to the same text" $
      confusableDidYouMean ["totally unrelated"] "don\x2019t panic"
        `shouldBe` Nothing

    it "finds nothing when the reference is already spelled exactly like an in-scope name" $
      -- (would not have been out of scope to begin with; not this helper's job)
      confusableDidYouMean ["don't panic"] "don't panic"
        `shouldBe` Nothing

  describe "confusableDidYouMeanFix (pure)" $ do
    let range = MkSrcRange (MkSrcPos 6 8) (MkSrcPos 6 21) 13 specUri

    it "offers the in-scope spelling, quoted, replacing the reference's own range" $
      confusableDidYouMeanFix range "don\x2019t panic" ["don't panic"] `shouldBe` Just MkQuickFix
        { title = "Replace with `don't panic`"
        , edits = [TextEdit (srcRangeToLspRange (Just range)) "`don't panic`"]
        }

    it "offers nothing when confusableDidYouMean itself finds nothing" $
      confusableDidYouMeanFix range "don\x2019t panic" ["unrelated"] `shouldBe` Nothing

  describe "straightenDocumentQuickFix (pure)" $ do
    it "offers nothing for an already-ASCII document" $
      straightenDocumentQuickFix specUri "GIVEN p IS A Person\n" `shouldBe` Nothing

    it "offers nothing when only ONE replacement would be made (that confusable has its own per-character fix already)" $
      straightenDocumentQuickFix specUri "DECIDE `x` IF p\x2019s age >= 18\n" `shouldBe` Nothing

    it "offers the whole-document edit once two or more replacements would be made, titled with the count" $ do
      let src = "DECIDE `is adult` IF p\x2019s age >= 18   \x2013 plain comment\n"
          (n, final) = straightenDocument specUri src
      n `shouldBe` 2
      straightenDocumentQuickFix specUri src `shouldBe` Just MkQuickFix
        { title = "Straighten all smart punctuation in this file (2 replacements)"
        , edits = [ TextEdit (Range (Position 0 0) (Position 1 0)) final ]
        }

    it "still offers the repair for a file that also has a tab, which is its own error with its own fix" $ do
      let src = "DECIDE\t`is adult` IF p\x2019s age >= 18   \x2013 plain comment\n"
          (n, final) = straightenDocument specUri src
      n `shouldBe` 2
      final `shouldBe` "DECIDE\t`is adult` IF p's age >= 18   -- plain comment\n"
      straightenDocumentQuickFix specUri src `shouldBe` Just MkQuickFix
        { title = "Straighten all smart punctuation in this file (2 replacements)"
        , edits = [ TextEdit (Range (Position 0 0) (Position 1 0)) final ]
        }

    it "replaces the no-break space it means after a tab that stays legal on the same line" $ do
      -- the offsets of the repair are character offsets, so the tab inside the
      -- string moves nothing
      straightenDocument specUri "DECIDE x IS \"a\tb\"\x00A0+ 1\n"
        `shouldBe` (1, "DECIDE x IS \"a\tb\" + 1\n")
      straightenDocument specUri "{- a\tb -}\x00A0\&DECIDE x IS 1\n"
        `shouldBe` (1, "{- a\tb -} DECIDE x IS 1\n")

    it "offers NOTHING when the repaired text would still fail to lex, even though n >= 2" $ do
      -- An en-dash comment on line 1 (fixed cleanly) plus an OPENING curly
      -- quote on line 2 whose closer is on neither the same line nor
      -- anywhere else in the document -- pairedQuoteCloser only looks ahead
      -- on the REST OF THE LINE, so straightenWith's fixed point turns this
      -- single curly quote into a lone straight `"`, which manufactures an
      -- unterminated string literal that swallows the rest of the file.
      -- Two replacements are made (n == 2), but the result never lexes --
      -- so the action must not claim a finished repair.
      let src = "GIVEN x IS A NUMBER   \x2013 note\nDECIDE y IS \x201Chello\n"
          (n, final) = straightenDocument specUri src
      n `shouldSatisfy` (>= 2)
      execLexer specUri final `shouldSatisfy` \case
        Left _ -> True
        Right _ -> False
      straightenDocumentQuickFix specUri src `shouldBe` Nothing

  describe "lexErrorQuickFixes (pure, from a real tab lexer error)" $ do
    it "puts spaces up to the next multiple of 8 columns in the place of the run of tabs" $
      case execLexer specUri "DECIDE x IS\n\t\t1\n" of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) ->
          lexErrorQuickFixes pErr `shouldBe`
            [ MkQuickFix
                { title = "Replace the tabs with spaces, each up to the next multiple of 8 columns"
                , edits = [ TextEdit (Range (Position 1 0) (Position 1 2)) (T.replicate 16 " ") ]
                }
            ]

    it "counts characters, not bytes, from the start of the line" $
      case execLexer specUri "DECIDE `\233` IS\t1\n" of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) ->
          map (.edits) (lexErrorQuickFixes pErr) `shouldBe`
            [ [ TextEdit (Range (Position 0 13) (Position 0 14)) "   " ] ]

    it "counts the columns of a wide character, and puts the edit where an editor counts characters" $
      case execLexer specUri "DECIDE `\26085\26412`\tIS 1\n" of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) ->
          map (.edits) (lexErrorQuickFixes pErr) `shouldBe`
            [ [ TextEdit (Range (Position 0 11) (Position 0 12)) "   " ] ]

    it "offers no fix on a line where a character above U+FFFF comes before the tab, and keeps the error" $
      case execLexer specUri "DECIDE `x \128512` IS\t1\n" of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) -> do
          lexErrorQuickFixes pErr `shouldBe` []
          pErr.code `shouldBe` "parse/tab-character"

    it "leaves a file that lexes, with each tab in the layout it had under the old rule" $ do
      let src = "GIVEN x IS A NUMBER\nGIVETH A NUMBER\nDECIDE f x IS\n\tx PLUS 1\n"
      case execLexer specUri src of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) -> case lexErrorQuickFixes pErr of
          [fix] -> do
            let fixed = T.replace "\t" (T.concat [ e._newText | e <- fix.edits ]) src
            fixed `shouldBe` "GIVEN x IS A NUMBER\nGIVETH A NUMBER\nDECIDE f x IS\n        x PLUS 1\n"
            execLexer specUri fixed `shouldSatisfy` \case
              Right _ -> True
              Left _ -> False
          other -> expectationFailure ("expected one fix, got " <> show (length other))

  describe "lexErrorQuickFixes (pure, from a real confusable-character lexer error)" $ do
    it "offers a single replacement fix for an unpaired confusable (a genitive apostrophe)" $ do
      case execLexer specUri "DECIDE `x` IF p\x2019s age >= 18\n" of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) -> do
          let fixes = lexErrorQuickFixes pErr
          map (.title) fixes `shouldBe` ["Replace with `'`"]

    it "offers the dash's alternative spelling alongside its default, arithmetic-shaped preferred" $ do
      -- "3 \x2013 4" -- a single space before the dash: dashReplacementFor
      -- classifies this as arithmetic-shaped, so the plain hyphen leads.
      case execLexer specUri "3 \x2013 4\n" of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) -> do
          let fixes = lexErrorQuickFixes pErr
          map (.title) fixes `shouldBe`
            [ "Replace with `-`"
            , "Replace with `--` (start a comment)"
            ]

    it "offers the dash's alternative spelling alongside its default, comment-shaped preferred" $ do
      -- "18   \x2013 plain comment": two-or-more spaces before the dash is
      -- comment-shaped (dashReplacementFor), so `--` must be FIRST/preferred
      -- here -- the per-diagnostic fix has to agree with what the
      -- whole-document straighten would do for this identical position.
      case execLexer specUri "18   \x2013 plain comment\n" of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) -> do
          let fixes = lexErrorQuickFixes pErr
          map (.title) fixes `shouldBe`
            [ "Replace with `--` (start a comment)"
            , "Replace with `-`"
            ]

    it "offers the dash's alternative spelling alongside its default, start-of-line preferred" $ do
      -- A dash as the very first character on its line is comment-shaped
      -- too (empty `lineBefore`), matching smart-dash-comment.l4's fixture.
      case execLexer specUri "\x2013 plain comment\n" of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) -> do
          let fixes = lexErrorQuickFixes pErr
          map (.title) fixes `shouldBe`
            [ "Replace with `--` (start a comment)"
            , "Replace with `-`"
            ]

    it "offers ONE paired fix for an opening curly quote with a matching closer on the same line" $ do
      case execLexer specUri "#EVAL x (Person WITH name IS \x201C\&Alice\x201D)\n" of
        Right _ -> expectationFailure "expected this to fail lexing"
        Left (pErr :| _) -> case lexErrorQuickFixes pErr of
          [pairFix, singleFix] -> do
            pairFix.title `shouldBe` "Straighten this pair of quotes"
            singleFix.title `shouldBe` "Replace with `\"`"
            -- the pair fix touches BOTH quotes in one edit
            length pairFix.edits `shouldBe` 2
          other -> expectationFailure ("expected exactly two fixes, got " <> show (length other))

  describe "nbspQuickFix (pure)" $
    it "replaces exactly the offending character with an ordinary space" $ do
      let range = MkSrcRange (MkSrcPos 3 5) (MkSrcPos 3 6) 1 specUri
          fix = nbspQuickFix range
      fix.title `shouldBe` "Replace with an ordinary space"
      fix.edits `shouldBe` [TextEdit (srcRangeToLspRange (Just range)) " "]

  describe "the NBSP lint's Rules.hs wiring, end to end (the GetLexTokens Shake rule itself, not just the pure scan/fix)" $ do
    it "publishes a Warning diagnostic, source \"linter\", for a real no-break space" $ do
      diags <- nbspDiagnosticsFor "nbsp-warning" $
        T.pack "GIVEN\x00A0p IS A NUMBER\nGIVETH A NUMBER\nDECIDE f IS p\n"
      case [ d | FileDiagnostic{fdLspDiagnostic = d} <- diags, d._source == Just "linter" ] of
        [d] -> do
          d._severity `shouldBe` Just DiagnosticSeverity_Warning
          d._message `shouldSatisfy` T.isInfixOf "non-breaking space"
        other -> expectationFailure ("expected exactly one \"linter\" diagnostic, got " <> show (length other))

    it "publishes nothing when the document has no no-break space" $ do
      diags <- nbspDiagnosticsFor "nbsp-clean" $
        T.pack "GIVEN p IS A NUMBER\nGIVETH A NUMBER\nDECIDE f IS p\n"
      [ () | FileDiagnostic{fdLspDiagnostic = d} <- diags, d._source == Just "linter" ]
        `shouldBe` []

  describe "end to end: the did-you-mean fix through the real checker" $ do
    it "reference curly, declaration straight" $ do
      mFix <- confusableFixFor "curly-ref" $ T.unlines
        [ "GIVETH A BOOLEAN"
        , "DECIDE `don't panic` IF TRUE"
        , ""
        , "GIVETH A BOOLEAN"
        , "DECIDE `check` IF `don\x2019t panic`"
        ]
      fmap (.title) mFix `shouldBe` Just "Replace with `don't panic`"

    it "reference straight, declaration curly" $ do
      mFix <- confusableFixFor "curly-decl" $ T.unlines
        [ "GIVETH A BOOLEAN"
        , "DECIDE `don\x2019t panic` IF TRUE"
        , ""
        , "GIVETH A BOOLEAN"
        , "DECIDE `check` IF `don't panic`"
        ]
      fmap (.title) mFix `shouldBe` Just "Replace with `don\x2019t panic`"

-- | Lex a module written to a scratch file through the REAL 'GetLexTokens'
-- Shake rule and hand back every diagnostic it published — the wiring in
-- "LSP.L4.Rules" that scans lexed tokens for a no-break space and publishes
-- the NBSP lint's Warning diagnostic, not just its pure halves
-- ('L4.SmartPunctuation.nbspHitsInToken' and 'nbspQuickFix', which
-- 'SmartPunctuationSpec' and the two describe blocks above already cover).
-- Runs 'GetLexTokens' directly rather than 'TypeCheck', so this proves the
-- diagnostic-publishing path even for a document nothing downstream would
-- ever type-check.
nbspDiagnosticsFor :: String -> T.Text -> IO [FileDiagnostic]
nbspDiagnosticsFor stem source = do
  tmp <- getTemporaryDirectory
  let dir = tmp </> "jl4-smart-punctuation-actions-spec"
      path = dir </> (stem <> ".l4")
  createDirectoryIfMissing True dir
  T.writeFile path source
  evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
  (_, diags, ()) <- oneshotL4ActionAndDiagnostics evalConfig path \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    _ <- Shake.use GetLexTokens uri
    pure ()
  pure diags

-- | Type-check a module written to a scratch file and hand back the
-- did-you-mean fix the checker's first out-of-scope name earns — the same
-- shape as "OutOfScopeGivenFixSpec"'s @fixFor@, but for the confusable-
-- character quick fix instead of the GIVEN quick fix.
confusableFixFor :: String -> T.Text -> IO (Maybe QuickFix)
confusableFixFor stem source = do
  tmp <- getTemporaryDirectory
  let dir = tmp </> "jl4-smart-punctuation-actions-spec"
      path = dir </> (stem <> ".l4")
  createDirectoryIfMissing True dir
  T.writeFile path source
  evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
  (_, mFix) <- oneshotL4ActionAndErrors evalConfig path \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _   <- Shake.addVirtualFileFromFS nfp
    mTc <- Shake.use TypeCheck uri
    pure do
      tc <- mTc
      (name, _ty) <- firstOutOfScope tc
      range <- rangeOf name
      let refRaw = rawNameToText (rawName name)
          inScopeRaw = inScopeRawNamesAt range.start tc
      confusableDidYouMeanFix range refRaw inScopeRaw
  pure mFix

-- | The first name the checker could not find a definition for.
firstOutOfScope :: TypeCheckResult -> Maybe (Name, Type' Resolved)
firstOutOfScope tc =
  listToMaybe
    [ (name, ty)
    | MkCheckErrorWithContext (OutOfScopeError name ty) _ <- tc.errors
    ]
