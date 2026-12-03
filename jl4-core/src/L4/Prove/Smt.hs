-- | SMT-LIB2 text for @l4 prove@ (VERIFICATION-BACKEND-LOWERING-SPEC R-V6).
--
-- Plain s-expressions, a printer and a reader, and nothing that knows about a
-- particular solver: R-V6 asks for portable text, with no z3-specific options
-- or tactics, so that cvc5 is a free second opinion on any @unsat@, and for an
-- emitter narrow enough that an @sbv@ backend is a swap of one module (D3).
-- @l4 prove@ asks cvc5 the same script where z3 gives no answer
-- (smucclaw/l4-ide#1098), and this reader reads both solvers' replies.
--
-- __Identifiers.__ Every symbol that comes from an L4 name is a quoted symbol
-- with a namespace prefix ('userSymbol'). Quoting alone is not enough: in
-- SMT-LIB @|pi|@ and @pi@ are the same symbol, and Z3 5.1.0 rejects a user
-- declaration that clashes with a built-in name such as @pi@. A prefix that no
-- theory symbol starts with is what makes the clash impossible.
-- One place writes such a symbol without its bars: the index of a
-- constructor's tester ('constructorTester'), which cvc5 1.1.2 refuses as a
-- quoted symbol. A constructor's name is spelled by 'simpleName' instead of
-- 'escapeName', so that its symbol is always a simple one.
module L4.Prove.Smt
  ( SExpr (..)
  , renderSExpr
  , renderScript
  , userSymbol
  , escapeName
  , simpleName
  , constructorTester
  , bareIfSimple
  , duplicateDeclarations
  , realLit
  , readRational
  , parseSExprs
  , parseSExprsPrefix
  , CheckSat (..)
  , readCheckSat
  ) where

import Base
import qualified Data.Char as Char
import Data.Ratio (denominator, numerator, (%))
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import Numeric (showHex)

-- | An s-expression. An 'Atom' is printed exactly as it is held, so a quoted
-- symbol keeps its bars.
data SExpr
  = Atom !Text
  | SList ![SExpr]
  deriving stock (Eq, Ord, Show, Generic)

renderSExpr :: SExpr -> Text
renderSExpr = \case
  Atom t  -> t
  SList xs -> "(" <> Text.unwords (map renderSExpr xs) <> ")"

-- | One command per line.
renderScript :: [SExpr] -> Text
renderScript = Text.unlines . map renderSExpr

-- | A quoted symbol for an L4 name: @|<prefix><name>|@, the name escaped by
-- 'escapeName'.
userSymbol :: Text -> Text -> Text
userSymbol prefix name = "|" <> prefix <> escapeName name <> "|"

-- | The tester @((_ is c) s)@: does @s@ hold the constructor @c@?
--
-- The constructor is written bare when 'bareIfSimple' allows it. SMT-LIB 2.6
-- (§3.3) lets an index be any symbol, quoted or not, but cvc5 1.1.2 refuses a
-- quoted one ("Expected index while parsing indexed identifier, got
-- `|l4C_red|` (QUOTED_SYMBOL)", measured 2026-12-03); z3 4.8.12 reads both
-- spellings. Every constructor symbol is simple ('simpleName'); one that was
-- not would keep its bars, and cvc5 1.1.2 could not read its tester.
constructorTester :: Text -> SExpr -> SExpr
constructorTester ctor s = SList [SList [Atom "_", Atom "is", Atom (bareIfSimple ctor)], s]

-- | A quoted symbol the prove lowering made, without its bars, when the text inside
-- is an SMT-LIB simple symbol; otherwise the symbol unchanged. SMT-LIB 2.6
-- (§3.1) makes @|s|@ and @s@ one symbol when @s@ is simple: ASCII letters,
-- digits and @~!\@$%^&*_-+=<>.?/@, not starting with a digit, and not a
-- reserved word. The text must also start with @l4@, as every prefix
-- 'userSymbol' and the lowering use does: no reserved word, theory symbol or
-- symbol reserved for the solver (those starting with @\@@ or @.@) does.
bareIfSimple :: Text -> Text
bareIfSimple sym = case Text.stripPrefix "|" sym >>= Text.stripSuffix "|" of
  Just inner | "l4" `Text.isPrefixOf` inner, Text.all simpleSymbolChar inner -> inner
  _ -> sym

-- | Spell an L4 name in the characters of an SMT-LIB simple symbol only,
-- INJECTIVELY, for a constructor's symbol ('constructorTester'). @_@ is the
-- escape character: @__@ is @_@, and @_u@ starts the lower-case hexadecimal
-- code point of any character a simple symbol cannot hold (a space, a letter
-- outside ASCII, @#@, @|@ …), ended by @_@. So @pale blue@ is
-- @pale_u20_blue@. Wherever a character's spelling begins, @_@ is followed by
-- @_@ or @u@, so the text decodes left to right in exactly one way.
simpleName :: Text -> Text
simpleName = Text.concatMap \case
  '_' -> "__"
  c | simpleSymbolChar c -> Text.singleton c
    | otherwise -> "_u" <> Text.pack (showHex (Char.ord c) "") <> "_"

-- | A character an SMT-LIB 2.6 simple symbol may hold (§3.1): an ASCII letter,
-- a digit, or one of @~!\@$%^&*_-+=<>.?/@.
simpleSymbolChar :: Char -> Bool
simpleSymbolChar c = Char.isAsciiUpper c || Char.isAsciiLower c || Char.isDigit c
  || c `elem` ("~!@$%^&*_-+=<>.?/" :: String)

-- | Escape an L4 name for the inside of a quoted symbol, INJECTIVELY.
--
-- A quoted symbol cannot hold @|@ or @\\@, so they must change; mapping both
-- to @_@ (as the first version did) made @a|b@ and @a_b@ one symbol, and two
-- parameters so named became duplicate binders that z3 accepts, the inner
-- shadowing the outer: a wrong @proved@ (audit of #784, finding 1). Here @_@
-- is the escape character and always starts a pair: @__@ is @_@, @_p@ is @|@,
-- @_b@ is @\\@ and @_h@ is @#@, so @#@ is free to join a symbol's parts and
-- to number a shadowed name, and the escaped text decodes left to right in
-- exactly one way.
escapeName :: Text -> Text
escapeName = Text.concatMap \case
  '_'  -> "__"
  '|'  -> "_p"
  '\\' -> "_b"
  '#'  -> "_h"
  c    -> Text.singleton c

-- | Every symbol a script declares more than once at top level (constants,
-- functions, sorts, constructors, selectors), and every one bound twice in a
-- single @define-fun@'s parameter list. A solver may accept a duplicate binder
-- and shadow one with the other, so a non-empty answer is an encoding defect
-- however the solver answers.
duplicateDeclarations :: [SExpr] -> [Text]
duplicateDeclarations cmds = dups topLevel <> concatMap dups binderLists
 where
  topLevel = concatMap declared cmds
  declared = \case
    SList [Atom "declare-const", Atom n, _] -> [n]
    SList (Atom "define-fun" : Atom n : _) -> [n]
    SList [Atom "declare-datatypes", SList sorts, SList bodies] ->
      [ n | SList (Atom n : _) <- sorts ]
      <> [ n | SList ctors <- bodies, ctor <- ctors, n <- ctorNames ctor ]
    _ -> []
  ctorNames = \case
    Atom c -> [c]
    SList (Atom c : fields) -> c : [ f | SList [Atom f, _] <- fields ]
    _ -> []
  binderLists = [ [ p | SList [Atom p, _] <- params ] | SList (Atom "define-fun" : _ : SList params : _) <- cmds ]
  dups xs = [ x | (x, k) <- Map.toList (Map.fromListWith (+) [ (x, 1 :: Int) | x <- xs ]), k > 1 ]

-- | A rational as an SMT-LIB @Real@ term: @3.0@, @(/ 1.0 3.0)@, @(- 2.0)@.
realLit :: Rational -> SExpr
realLit r
  | r < 0     = SList [Atom "-", realLit (negate r)]
  | denominator r == 1 = Atom (dec (numerator r))
  | otherwise = SList [Atom "/", Atom (dec (numerator r)), Atom (dec (denominator r))]
 where
  dec n = Text.pack (show n) <> ".0"

-- | Read a model value of sort @Real@ back. Accepts what solvers print for a
-- rational: a numeral, a decimal, @(- x)@ and @(/ x y)@. Anything else (an
-- algebraic number from non-linear arithmetic, say) is 'Nothing', and the
-- caller must say so rather than guess.
readRational :: SExpr -> Maybe Rational
readRational = \case
  Atom t -> readDecimal t
  SList [Atom "-", x] -> negate <$> readRational x
  SList [Atom "/", x, y] -> do
    a <- readRational x
    b <- readRational y
    if b == 0 then Nothing else Just (a / b)
  _ -> Nothing
 where
  readDecimal t = case Text.splitOn "." t of
    [i] | isDigits i -> Just (fromInteger (read (Text.unpack i)))
    [i, f] | isDigits i, Text.all Char.isDigit f ->
      Just (fromInteger (read (Text.unpack i))
            + (if Text.null f then 0 else read (Text.unpack f) % (10 ^ Text.length f)))
    _ -> Nothing
  isDigits s = not (Text.null s) && Text.all Char.isDigit s

-- | Parse a solver's whole output into its top-level s-expressions.
parseSExprs :: Text -> Either Text [SExpr]
parseSExprs t = case parseSExprsPrefix t of
  (es, Nothing) -> Right es
  (_, Just why) -> Left why

-- | The top-level s-expressions of a solver's output up to the first one that
-- cannot be parsed, and why parsing stopped there ('Nothing' when it reached
-- the end). A solver's answer is its first expression, and what follows it
-- (the error a solver prints for a @get-value@ after @unsat@, say) need not
-- be understood for the answer to be read (smucclaw/l4-ide#1098).
parseSExprsPrefix :: Text -> ([SExpr], Maybe Text)
parseSExprsPrefix = go []
 where
  go acc s = case Text.uncons (skip s) of
    Nothing -> (reverse acc, Nothing)
    Just _  -> case one (skip s) of
      Left why -> (reverse acc, Just why)
      Right (e, rest) -> go (e : acc) rest

  skip s =
    let s' = Text.dropWhile Char.isSpace s
    in if ";" `Text.isPrefixOf` s'
         then skip (Text.dropWhile (/= '\n') s')
         else s'

  one s = case Text.uncons s of
    Just ('(', rest) -> list [] rest
    Just (')', _)    -> Left "unexpected ')'"
    Just ('|', rest) ->
      let (body, rest') = Text.breakOn "|" rest
      in if Text.null rest'
           then Left "unterminated quoted symbol"
           else Right (Atom ("|" <> body <> "|"), Text.drop 1 rest')
    Just ('"', rest) -> stringLit "" rest
    Just _ ->
      let (tok, rest) = Text.break (\c -> Char.isSpace c || c == '(' || c == ')') s
      in Right (Atom tok, rest)
    Nothing -> Left "unexpected end of input"

  list acc s = case Text.uncons (skip s) of
    Just (')', rest) -> Right (SList (reverse acc), rest)
    Just _ -> do
      (e, rest) <- one (skip s)
      list (e : acc) rest
    Nothing -> Left "unterminated list"

  -- SMT-LIB escapes a double quote inside a string literal by doubling it.
  stringLit acc s =
    let (body, rest) = Text.breakOn "\"" s
    in case Text.uncons (Text.drop 1 rest) of
         _ | Text.null rest -> Left "unterminated string literal"
         Just ('"', rest') -> stringLit (acc <> body <> "\"") rest'
         _ -> Right (Atom ("\"" <> acc <> body <> "\""), Text.drop 1 rest)

-- | The answer to a @(check-sat)@.
data CheckSat = CsSat | CsUnsat | CsUnknown
  deriving stock (Eq, Show)

readCheckSat :: SExpr -> Maybe CheckSat
readCheckSat = \case
  Atom "sat"     -> Just CsSat
  Atom "unsat"   -> Just CsUnsat
  Atom "unknown" -> Just CsUnknown
  _              -> Nothing
