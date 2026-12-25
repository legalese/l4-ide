-- | The solvers that the @l4@ commands and the language server ask: how each is
-- found, started, limited and read. The one place where that is decided.
--
-- A solver is a subprocess reading SMT-LIB2 text, never a library (R-V6): z3
-- (@Z3_EXE@ if set, else the z3 shipped beside this program, else @z3@ on
-- @PATH@), cvc5 (@CVC5_EXE@, else @cvc5@ on @PATH@) and Axeyum (@AXEYUM_EXE@,
-- else @l4-axeyum@ or @axeyum@ on @PATH@), which is experimental and is asked
-- only where it is named. None is looked for in the current directory.
-- z3 is given a memory limit, 'solverMemoryMB' unless @Z3_MEMORY_MB@ sets another.
module LSP.L4.Analysis.Solver
  ( Solver (..)
  , SolverKind (..)
  , kindName
  , kindEnv
  , readSolverKind
  , findZ3
  , lookForZ3
  , badMemoryLimit
  , Chain (..)
  , Second (..)
  , resolveChain
  , twiceNamed
  , shortVersion
  ) where

import Base
import qualified Base.Text as Text
import Control.Exception (IOException, try)
import Data.Char (isDigit)
import Data.Functor ((<&>))
import System.Directory (canonicalizePath, doesFileExist, findExecutablesInDirectories)
import System.Environment (getExecutablePath, lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath (getSearchPath, takeDirectory)

import L4.Prove.Engine (Chain (..), Second (..), Solver (..))
import L4.Prove.Restate (restating)

import LSP.L4.Analysis.Report (Surface (..), oneLine)
import LSP.L4.SolverProcess (runSolver)

-- | The solvers a run can ask (smucclaw/l4-ide#1098).
data SolverKind = Z3 | Cvc5 | Axeyum
  deriving stock (Eq, Show)

kindName :: SolverKind -> Text
kindName = \case
  Z3 -> "z3"
  Cvc5 -> "cvc5"
  Axeyum -> "axeyum"

-- | The variable that names a solver's executable.
kindEnv :: SolverKind -> Text
kindEnv = \case
  Z3 -> "Z3_EXE"
  Cvc5 -> "CVC5_EXE"
  Axeyum -> "AXEYUM_EXE"

-- | How each solver is told to read SMT-LIB2 on standard input. cvc5 1.4.2
-- reads it so, and answers as it does given the script as a file (measured
-- 2026-11-25 on every script of the l4 prove fixtures). @--dag-thresh=0@
-- makes cvc5 print each model value in full: by default it abbreviates a
-- part that occurs twice with @let@, which 'liftModelValue' does not read,
-- so a counterexample whose two fields hold equal records was unknown. On
-- the 26 scripts of the l4 prove fixtures, the flag changes that one model
-- and no other byte of output (measured 2026-11-25).
--
-- Axeyum is told the seconds it has, a tenth less than the limit kept here.
-- It shares its time out by that: of 817 restated scripts, told nothing, it had
-- not answered 13 when it was stopped at 4 s, to which it said sat when told 3 s.
-- (Two others it proved inside the 4 s and not when told 3. Measured at
-- b7cecdf420, 2026-12-23.) The driver of experiments/axeyum also needs to know, to
-- give a proof without its certificate when that is not ready in time.
--
-- The other two are given two seconds more than the limit kept here, which so
-- decides nothing while @l4@ is there to keep it. It is for when @l4@ is ended
-- by SIGKILL, which it cannot catch ("LSP.L4.SolverProcess"): the solver then
-- stops itself (legalese/l4-ide#1275).
kindArgs :: SolverKind -> Maybe Int -> Int -> [String]
kindArgs k limit secs = case k of
  Z3 -> ["-smt2", "-in"] <> [ "-memory:" <> show mb | Just mb <- [limit] ] <> ["-T:" <> show (secs + 2)]
  Cvc5 -> ["--lang=smt2", "--dag-thresh=0", "--tlimit=" <> show ((secs + 2) * 1000)]
  Axeyum -> ["-", "--timeout-ms", show (secs * 900)] <> foldMap axeyumMemory limit

-- | How Axeyum is told the memory it may use. Its driver (experiments/axeyum) knows
-- this flag; a driver built before the flag, and Axeyum's own command at b7cecdf420,
-- refuse it, and so give no version when it is there ('openSolver').
-- What fills the memory can be the certificate of a proof already found: two
-- questions of the l4 prove fixtures were proved within 0.3 s, and making the
-- certificates took 4 GB in the second after (2026-12-24). The driver then gives
-- the proof without its certificate.
axeyumMemory :: Int -> [String]
axeyumMemory mb = ["--memory-limit-mb", show mb]

-- | The memory z3 may use, and Axeyum, in megabytes: a question that needs more
-- is unknown, "the solver ran out of memory". z3 stops itself at the limit,
-- prints @(error "out of memory")@ and exits with status 101 (measured on
-- z3 4.16.0: with `-memory:8` on a three-line script, and with `-memory:2048`
-- on the question that took z3 past 4 GB in under seven seconds, where it
-- stopped after 2.9 s at a footprint of 2,041 MB).
-- cvc5 is given no limit: no flag for one is known here (decided by Claude
-- 2026-12-04, pending Meng's review: the number, and answering unknown).
solverMemoryMB :: Int
solverMemoryMB = 2048

-- | The variable that gives z3 another memory limit, in megabytes: for a
-- machine with less memory than 'solverMemoryMB' to spare.
z3MemoryEnv :: Text
z3MemoryEnv = "Z3_MEMORY_MB"

-- | The memory limit a solver is given, in megabytes: z3's is 'solverMemoryMB',
-- or what @Z3_MEMORY_MB@ says; Axeyum has 'solverMemoryMB', if its program
-- takes a limit ('openSolver'); cvc5 is given none. A @Z3_MEMORY_MB@ that is
-- not a whole number from 1 to 'maxMemoryMB' is a hard failure, as a @Z3_EXE@
-- that names nothing is: the limit was asked for, and is not guessed at.
memoryLimit :: SolverKind -> IO (Either Text (Maybe Int))
memoryLimit = \case
  Cvc5 -> pure (Right Nothing)
  Axeyum -> pure (Right (Just solverMemoryMB))
  Z3 -> lookupEnv (Text.unpack z3MemoryEnv) <&> \case
    Nothing -> Right (Just solverMemoryMB)
    Just "" -> Right (Just solverMemoryMB)
    Just s
      | all isDigit s, length s <= 7, let n = read s :: Int, n >= 1, n <= maxMemoryMB -> Right (Just n)
      | otherwise -> Left (z3MemoryEnv <> " is set to " <> Text.pack s <> ", which is not a whole number of megabytes from 1 to " <> tshow maxMemoryMB)

-- | What is wrong with @Z3_MEMORY_MB@, if anything is.
badMemoryLimit :: IO (Maybe Text)
badMemoryLimit = either Just (const Nothing) <$> memoryLimit Z3

-- | The largest memory limit @Z3_MEMORY_MB@ may set: 1 TB.
maxMemoryMB :: Int
maxMemoryMB = 1048576

-- | z3 at its memory limit prints @(error "out of memory")@, on standard error
-- (and the row reads it there); on standard output is read too. Axeyum's driver
-- does the same. cvc5, when it cannot allocate, dies of @std::bad_alloc@ (status
-- 134, on standard error); that is read as running out of memory too.
outOfMemory :: Text -> Bool
outOfMemory t = Text.isInfixOf "(error \"out of memory\")" t || Text.isInfixOf "std::bad_alloc" t

memoryText :: Maybe Int -> Text
memoryText = \case
  Just mb -> "the solver ran out of memory (limit " <> tshow mb <> " MB)"
  Nothing -> "the solver ran out of memory (l4 prove gives it no limit)"

-- | What to say of a solver that has given no answer, though it ran: it
-- crashed, was killed, stopped at a limit it enforces on itself, or printed
-- nothing. @out@ is what it printed on standard output, @err@ on standard error.
describeExit :: ExitCode -> String -> String -> Text
describeExit code err out =
  "the solver " <> what <> printed <> (if Text.null why then "" else ": " <> why)
 where
  what = case code of
    ExitFailure n | n < 0 -> "was killed by signal " <> tshow (negate n)
                  | otherwise -> "exited with status " <> tshow n
    ExitSuccess -> "exited normally"
  printed | Text.null (Text.strip (Text.pack out)) = " and printed nothing"
          | otherwise = " after printing part of an answer"
  why = Text.take 200 (oneLine (Text.pack err))

-- | Did the solver stop on a signal, or with a status it does not end with when
-- it has answered? Then it has not answered, whatever it printed.
-- z3 exits 1 after the @(error ...)@ it prints beside an @unsat@ (the script's
-- closing get-value has no model to read, measured on z3 4.16.0), so 0 and 1
-- are statuses of a solver that answered; 101 is its out-of-memory status, and
-- 134 and 139 are an abort and a segmentation fault. Axeyum's own command exits
-- 3 in the place of z3's 1 (measured at b7cecdf420), and the driver in
-- experiments/axeyum exits 0, or 2 or 3 having printed nothing; a Rust program
-- that panics exits 101. cvc5's are not measured, and are not read.
stoppedAbnormally :: SolverKind -> ExitCode -> Bool
stoppedAbnormally k = \case
  ExitSuccess -> False
  ExitFailure n -> case k of
    Z3 -> n < 0 || n >= 2
    Axeyum -> n < 0 || n > 3
    Cvc5 -> False

-- | A solver by its name, of those that are offered there.
readSolverKind :: [SolverKind] -> String -> Either String SolverKind
readSolverKind offered name = case find ((== name) . Text.unpack . kindName) offered of
  Just k -> Right k
  Nothing -> Left ("unknown solver " <> name <> ": the solvers are " <> listed (map (Text.unpack . kindName) offered))
 where
  listed = \case
    [] -> "none"
    [x] -> x
    xs -> intercalate ", " (init xs) <> " and " <> last xs

-- | Where a solver is: its variable first (a path that does not exist is a
-- hard failure, 'Left'), then, for z3, the one shipped beside this program,
-- then its name ('pathNames') on @PATH@ ('Right' 'Nothing' when it is in neither place).
-- The middle step is #978's (main), carried by the sync of 2026-12-19.
locateSolver :: SolverKind -> IO (Either Text (Maybe FilePath))
locateSolver k = do
  configured <- lookupEnv (Text.unpack (kindEnv k))
  case configured of
    Just p | not (null p) -> do
      ok <- doesFileExist p
      pure (if ok then Right (Just p) else Left (kindEnv k <> " is set to " <> Text.pack p <> ", which does not exist"))
    _ -> do
      shipped <- case k of
        Z3 -> besideProgram "z3"
        _ -> pure Nothing
      Right . listToMaybe . catMaybes . (shipped :) <$> traverse onPath (pathNames k)

-- | What each solver's program is called. For Axeyum, the driver that
-- experiments/axeyum builds comes first, since it says more about an answer
-- than Axeyum's own command does.
pathNames :: SolverKind -> [String]
pathNames = \case
  Axeyum -> ["l4-axeyum", "axeyum"]
  k -> [Text.unpack (kindName k)]

-- | The executable of this name in the folder that holds this program, with
-- links followed: the VS Code extension ships the z3 that l4-ide pins
-- (@etc/z3.pin@) beside @l4@, so that the l4 a link on @PATH@
-- points to finds it too. That folder is the installer's, not the user's,
-- unlike the current directory.
besideProgram :: String -> IO (Maybe FilePath)
besideProgram name =
  try (getExecutablePath >>= canonicalizePath) >>= \case
    Left (_ :: IOException) -> pure Nothing
    Right exe -> listToMaybe <$> findExecutablesInDirectories [takeDirectory exe] name

-- | The first executable of this name in a directory on @PATH@, and nowhere
-- else (with @.exe@ added on Windows). Not 'System.Directory.findExecutable':
-- on Windows that also looks in the current folder, so a @z3.exe@ left in a
-- folder of rules would be run by whoever runs @l4 prove@ there (from main's
-- #938).
onPath :: String -> IO (Maybe FilePath)
onPath name = do
  dirs <- getSearchPath
  listToMaybe <$> findExecutablesInDirectories dirs name

-- | Ask the solver at this path for its version, and wrap it, with its
-- memory limit read now (a bad @Z3_MEMORY_MB@ fails here, before z3 is run).
-- The version has 'startSeconds' of the 'Surface' to come.
openSolver :: Surface -> SolverKind -> FilePath -> IO (Either Text Solver)
openSolver surface k exe = memoryLimit k >>= either (pure . Left) (openWith surface k exe)

openWith :: Surface -> SolverKind -> FilePath -> Maybe Int -> IO (Either Text Solver)
openWith surface k exe memory = do
  -- a solver that gives its version with the memory flag before it takes the flag
  withFlag <- versionAfter (if k == Axeyum then foldMap axeyumMemory memory else [])
  let refused = k == Axeyum && case withFlag of
        Right (Just (_, out, _)) -> null (words out)
        _ -> False
      limit = if refused then Nothing else memory
  r <- if refused then versionAfter [] else pure withFlag
  case r of
    Left (e :: IOException) -> pure (Left ("could not run " <> Text.pack exe <> ": " <> Text.pack (show e)))
    Right Nothing -> pure (Left ("could not run " <> Text.pack exe <> ": it did not answer --version within " <> tshow surface.startSeconds <> " s"))
    Right (Just (_, out, _)) -> let
      version = Text.strip (Text.pack (takeWhile (/= '\n') out))
     in pure $ Right $ asked Solver
      { solverName = kindName k
      , solverVersion = case version of
          -- Axeyum's own command had no @--version@ at b7cecdf420
          "" | k == Axeyum -> "Axeyum, which did not give its version"
          v -> v
      , solverRun = \secs script -> do
          -- the time limit is the driver's, not a solver option: the script
          -- stays portable (R-V6), and killing the process is solver-agnostic
          res <- try (runSolver secs exe (kindArgs k limit secs) (Text.unpack script))
          pure case res of
            Right Nothing -> Left ("timeout after " <> Text.pack (show secs) <> "s")
            Left (e :: IOException) -> Left ("the solver failed: " <> Text.pack (show e))
            Right (Just (code, out', err'))
              -- How z3 stopped is read before what it printed, since a solver
              -- that died has not answered, whatever it got as far as printing:
              -- `sat` and then a crash is not a `sat`, `unsat` and then a crash
              -- is not an `unsat`, and part of a model is no model.
              -- (Decided by Claude 2026-12-04, pending Meng's review: for z3, a
              -- crash, a status other than 0 and 1, and an exit with status 0
              -- that prints nothing are each no answer, and the next solver is
              -- asked.)
              -- This is z3's rule, measured on z3 4.16.0 (it exits 1 after
              -- `unsat`). cvc5's exit statuses are UNMEASURED here, so cvc5 is
              -- read as it was before the rule: a failure status with nothing
              -- printed is no answer, and what is printed is read as it is,
              -- whatever the status (what cannot be read, or says unknown, or
              -- is nothing at status 0, is no answer by 'readReply'). If a real
              -- cvc5 exits with some other status after `unsat`, that is how it
              -- would be answered.
              | outOfMemory (Text.pack err') || outOfMemory (Text.pack out') -> Left (memoryText limit)
              | stoppedAbnormally k code -> Left (describeExit code err' out')
              -- Axeyum's driver gives its reason for an `unknown` on standard error
              | k == Axeyum, "unknown" `Text.isPrefixOf` Text.pack out', not (null (words err')) ->
                  Left ("the solver said unknown: " <> oneLine (Text.pack err'))
              | Text.null (Text.strip (Text.pack out')), k == Z3 || code /= ExitSuccess -> Left (describeExit code err' out')
              | otherwise -> Right (Text.pack out')
      }
 where
  versionAfter :: [String] -> IO (Either IOException (Maybe (ExitCode, String, String)))
  versionAfter flags = try (runSolver surface.startSeconds exe (flags <> ["--version"]) "")
  -- Axeyum settles more of these scripts when whole numbers are put over Int, so
  -- it is sent an equivalent script ("L4.Prove.Restate", which has the figures).
  asked s = case k of
    Axeyum -> restating s
    _ -> s

-- | @Z3_EXE@ first (a path that does not exist is a hard failure), then the
-- z3 beside this program ('besideProgram'), then @z3@ on @PATH@.
findZ3 :: Surface -> IO (Either Text Solver)
findZ3 surface = locateSolver Z3 >>= \case
  Left why -> pure (Left why)
  Right Nothing -> pure (Left "no SMT solver found: set Z3_EXE or put z3 on PATH")
  Right (Just exe) -> openSolver surface Z3 exe

-- | 'findZ3' for a command that runs without a solver: 'Right Nothing' when
-- none is found, but a @Z3_EXE@ that names nothing, or a z3 that cannot be
-- run, is still a failure.
lookForZ3 :: Surface -> IO (Either Text (Maybe Solver))
lookForZ3 surface = locateSolver Z3 >>= \case
  Left why -> pure (Left why)
  Right Nothing -> pure (Right Nothing)
  Right (Just exe) -> fmap Just <$> openSolver surface Z3 exe

-- | The solvers for @--solver@'s list. Each named solver must be found. With
-- no @--solver@, z3 must be found and cvc5 is optional: it is looked for only
-- once an obligation needs it, so a run z3 answers starts no cvc5, but a
-- @CVC5_EXE@ that names nothing is a hard failure at once, as @Z3_EXE@'s is
-- (decided by Claude 2026-11-25, pending Meng's review).
resolveChain :: Surface -> [SolverKind] -> IO (Either Text Chain)
resolveChain surface = \case
  [] -> do
    mz3 <- findZ3 surface
    mcvc5 <- locateSolver Cvc5
    case (mz3, mcvc5) of
      (Left why, _) -> pure (Left why)
      (_, Left why) -> pure (Left why)
      (Right z3, Right mexe) -> do
        ref <- newIORef Nothing
        let find' = case mexe of
              Nothing -> pure (Left ("none found (set " <> kindEnv Cvc5 <> " or put cvc5 on PATH)"))
              Just exe -> first (\why -> "none (" <> why <> ")") <$> openSolver surface Cvc5 exe
            get' = readIORef ref >>= \case
              Just found -> pure found
              Nothing -> do
                found <- find'
                writeIORef ref (Just found)
                pure found
        pure (Right (Chain z3 (Just (Second get' (readIORef ref)))))
  kinds -> do
    found <- traverse named kinds
    pure case sequence found of
      Left why -> Left why
      Right (s : more) -> Right (Chain s (case more of
        (s2 : _) -> Just (Second (pure (Right s2)) (pure (Just (Right s2))))
        [] -> Nothing))
      Right [] -> Left "no solver was named"
 where
  named k = locateSolver k >>= \case
    Left why -> pure (Left why)
    Right Nothing -> pure (Left (surface.option "solver" <> " " <> kindName k <> " was asked for, but no " <> kindName k
                                 <> " was found: set " <> kindEnv k <> " or put " <> Text.pack (concat (take 1 (pathNames k))) <> " on PATH"))
    Right (Just exe) -> openSolver surface k exe

-- | A solver named twice in @--solver@'s list.
twiceNamed :: [SolverKind] -> Maybe SolverKind
twiceNamed ks = listToMaybe [ k | (k, n) <- [ (k, length (filter (== k) ks)) | k <- nub ks ], n > 1 ]

-- | A solver's version without the word size, which says nothing to a reader:
-- z3 says "Z3 version 4.15.4 - 64 bit".
shortVersion :: Solver -> Text
shortVersion s = Text.strip (Text.replace " - 64 bit" "" s.solverVersion)

tshow :: Show a => a -> Text
tshow = Text.pack . show
