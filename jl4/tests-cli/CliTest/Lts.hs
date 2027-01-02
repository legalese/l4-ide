-- | Black-box tests of @l4 lts@: what it prints for a file, with and without
-- the step log, as JSON, for a rule named on the command line, and what it
-- does when it cannot list anything.
--
-- The text of each list is pinned by the goldens of @LtsList@ in @jl4-test@;
-- here it is the command that is tested: its flags and its exit codes.
module CliTest.Lts (spec) where

import Data.Aeson (Value (..))
import Data.Foldable (forM_, toList)
import Data.List (isInfixOf, isPrefixOf)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common
import CliTest.Report (arrayAt, field, jsonRun, runner, stringAt, typeErrorFixture, within)

obligationFixture, prohibitionFixture, partyInputFixture, partyLimitFixture, zoneFixture, promissoryFixture, refuseFixture, saleFixture, noTraceFixture, contractsFixture, aheadFixture, notTriedFixture :: FilePath
obligationFixture = "examples" </> "lts" </> "obligation.l4"
-- rules whose party is an input of the rule, handed over or worked out in many shapes by the #TRACEs
partyInputFixture = "examples" </> "lts" </> "party-input.l4"
-- a party that takes 2000 nested calls to work out
partyLimitFixture = fixtureDir </> "lts-party-limit.l4"
-- a file that names its time zone as the timezone library documents, with its rules in an imported file
zoneFixture = fixtureDir </> "ltszone.l4"
prohibitionFixture = "examples" </> "lts" </> "prohibition.l4"
-- a #TRACE whose events are all stamped by a computed date
promissoryFixture = "examples" </> "legal" </> "promissory-note.l4"
-- the worked example on the reference page
saleFixture = ".." </> "doc" </> "reference" </> "regulative" </> "lts-list-example.l4"
-- a rule whose HENCE is a REFUSE the evaluator reaches
refuseFixture = fixtureDir </> "lts-refuse.l4"
noTraceFixture = fixtureDir </> "assert-clean.l4"
-- a contract nobody can keep, one with a wrong turn, and one with no end
aheadFixture = fixtureDir </> "lts-ahead.l4"
-- two contracts and no #TRACE
contractsFixture = fixtureDir </> "lts-contracts.l4"
-- a contract no sample value can be made for, and one that makes a request
notTriedFixture = fixtureDir </> "lts-not-tried.l4"
-- a contract whose obligations double, run for a long time, a short one, and none
doublingFixture :: FilePath
doublingFixture = fixtureDir </> "lts-doubling.l4"
requestsFixture :: FilePath
requestsFixture = fixtureDir </> "requests.l4"

-- | The other worked examples on the reference page, in the page's own directory.
pageExample :: String -> FilePath
pageExample name = ".." </> "doc" </> "reference" </> "regulative" </> ("lts-list-" <> name <> "-example.l4")

spec :: FilePath -> Spec
spec bin = describe "l4 lts" do
  let run = runner bin
      l4 = run Nothing

  it "lists every #TRACE: standing, what is owed, what would discharge or breach it, the next deadline" do
    (code, sout, _) <- l4 ["lts", obligationFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("rent — before anything has happened, the clock stands at 0" `isInfixOf`)
    sout `shouldSatisfy` ("Standing: in progress." `isInfixOf`)
    sout `shouldSatisfy` ("Tenant MUST `pay rent` — due by 7 (7 from now)" `isInfixOf`)
    sout `shouldSatisfy` ("Standing: FULFILLED — nothing more is owed." `isInfixOf`)
    sout `shouldSatisfy` ("Standing: BREACHED" `isInfixOf`)
    sout `shouldNotSatisfy` ("Steps, in order:" `isInfixOf`)

  it "--steps appends what the contract did with each event" do
    (code, sout, _) <- l4 ["lts", "--steps", obligationFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("Steps, in order:" `isInfixOf`)
    sout `shouldSatisfy` ("Tenant MUST — done; on to what follows" `isInfixOf`)

  it "--json prints one object per #TRACE, with the steps only under --steps" do
    (code, plain) <- jsonRun run ["lts", "--json", obligationFixture]
    code `shouldBe` ExitSuccess
    case plain of
      Array reports -> do
        length reports `shouldBe` 5
        mapM_ (\ r -> field "steps" r `shouldBe` Nothing) reports
        map (>>= stringAt "status") (map (field "standing") (toList reports))
          `shouldBe` [Just "inProgress", Just "inProgress", Just "fulfilled", Just "inProgress", Just "breached"]
      other -> expectationFailure ("expected an array, got " <> show other)
    (_, withSteps) <- jsonRun run ["lts", "--json", "--steps", obligationFixture]
    case withSteps of
      Array reports -> mapM_ (\ r -> field "steps" r `shouldSatisfy` (/= Nothing)) reports
      other -> expectationFailure ("expected an array, got " <> show other)

  it "--contract lists a rule at its outset, instead of the file's own #TRACEs" do
    (code, sout, _) <- l4 ["lts", "--contract", "rent", obligationFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("rent — before anything has happened" `isInfixOf`)
    length (filter ("the clock stands at" `isInfixOf`) (lines sout)) `shouldBe` 1

  it "--contract finds a rule whose name has spaces, written without backticks" do
    (code, sout, _) <- l4 ["lts", "--contract", "no subletting", prohibitionFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("`no subletting` — before anything has happened" `isInfixOf`)
    sout `shouldSatisfy` ("Tenant SHANT sublet — in force until 30 (30 from now)" `isInfixOf`)

  it "lists the worked example on the reference page as the page shows it" do
    (code, sout, _) <- l4 ["lts", saleFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("`sale contract` — after 1 event, the clock stands at 2" `isInfixOf`)
    sout `shouldSatisfy` ("Buyer MUST payment OF 100 — due by 9 (7 from now)" `isInfixOf`)
    sout `shouldSatisfy` ("Buyer does payment OF 100 now (at 2) → fulfilled" `isInfixOf`)
    sout `shouldSatisfy` ("Next deadline: 9 (Buyer: payment OF 100)" `isInfixOf`)

  -- The page quotes more of these outputs than this pins. These are the lines
  -- the test holds to the command: one to three of each example's quotes, not
  -- every line of every quoted block (the `--steps` excerpt is not pinned).
  it "prints some of the lines that the reference page quotes from its other examples" do
    (pcode, price, _) <- l4 ["lts", pageExample "price"]
    pcode `shouldBe` ExitSuccess
    price `shouldSatisfy` ("Buyer does payment OF price, with any `price` for which price AT LEAST 20 holds now (at 0) → fulfilled" `isInfixOf`)
    price `shouldSatisfy` ("the verdict above is one act's, not the set's: `price` = 20 was replayed, and another member may end elsewhere" `isInfixOf`)
    (acode, anything, _) <- l4 ["lts", pageExample "anything"]
    acode `shouldBe` ExitSuccess
    anything `shouldSatisfy` ("Buyer does anything now (at 2) → fulfilled" `isInfixOf`)
    anything `shouldSatisfy` ("this obligation's pattern matches any act by Buyer: the rule binds `return` rather than naming an act" `isInfixOf`)
    anything `shouldSatisfy` ("the verdict above is one act's, not the set's: `return` = delivery was replayed, and another member may end elsewhere" `isInfixOf`)
    (ecode, either', _) <- l4 ["lts", pageExample "either"]
    ecode `shouldBe` ExitSuccess
    either' `shouldSatisfy` ("`either duty` — after 1 event, the clock stands at 8 (the #TRACE on line 15)" `isInfixOf`)
    either' `shouldSatisfy` ("Standing: BREACHED — Landlord is in breach — \"no repair\"." `isInfixOf`)

  -- Its obligations double every two units of time, so at 60 there are a
  -- billion: without the limit the command grows until something stops it.
  it "stops at a contract with too many obligations in force, says so, and lists the rest" do
    within 60 (l4 ["lts", doublingFixture]) \ (code, sout, _) -> do
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Standing: could not be worked out — I stopped evaluating: more than 10000 obligations were open at once." `isInfixOf`)
      sout `shouldSatisfy` ("Next deadline: 2 (Carol: deliver)" `isInfixOf`)
      -- the look-ahead stops at contracts with many obligations, and says so
      sout `shouldSatisfy` ("with more than 100 obligations in force was not looked into" `isInfixOf`)
    -- `run` counts open obligations as it did, 10000 by default (`--max-open`)
    within 60 (l4 ["run", doublingFixture]) \ (code, sout, _) -> do
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("more than 10000 obligations were open at once" `isInfixOf`)

  it "--max-obligations sets how many may be in force, for l4 lts and l4 run" do
    -- at 7 there are ten
    (_, few, _) <- l4 ["lts", doublingFixture, "--max-obligations", "3"]
    few `shouldSatisfy` ("more than 3 obligations were open at once" `isInfixOf`)
    (_, enough, _) <- l4 ["lts", doublingFixture, "--max-obligations", "50"]
    enough `shouldNotSatisfy` ("more than 3 obligations" `isInfixOf`)
    length (filter ("more than 50 obligations" `isInfixOf`) (lines enough)) `shouldBe` 1
    (_, runFew, _) <- l4 ["run", doublingFixture, "--max-obligations", "3"]
    runFew `shouldSatisfy` ("More than 3 obligations would be in force at once" `isInfixOf`)
    (_, runEnough, _) <- l4 ["run", doublingFixture, "--max-obligations", "50"]
    runEnough `shouldNotSatisfy` ("More than 3 obligations" `isInfixOf`)
    (code, _, serr) <- l4 ["lts", doublingFixture, "--max-obligations", "0"]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("--max-obligations must be a whole number that is 1 or more, not 0" `isInfixOf`)

  it "--max-memory lowers or raises how many may be in force, unless --max-obligations or --max-open says" do
    -- 20 for each megabyte, and 10000 at 500, which is the default
    forM_ ["lts", "run", "trace"] \ verb -> do
      (_, few, few') <- l4 [verb, doublingFixture, "--max-memory", "1"]
      (few <> few') `shouldSatisfy` ("more than 20 obligations were open at once" `isInfixOf`)
      (_, open, open') <- l4 [verb, doublingFixture, "--max-memory", "1", "--max-open", "50"]
      (open <> open') `shouldNotSatisfy` ("more than 20 obligations" `isInfixOf`)
      (open <> open') `shouldSatisfy` ("more than 50 obligations were open at once" `isInfixOf`)
    forM_ ["lts", "run"] \ verb -> do
      (_, sout, _) <- l4 [verb, doublingFixture, "--max-memory", "1", "--max-obligations", "50"]
      sout `shouldNotSatisfy` ("ore than 20 obligations" `isInfixOf`)
      -- `run` still holds what is open at once to its default, as --max-obligations alone does there
      sout `shouldSatisfy` ((if verb == "lts" then "more than 50 obligations" else "more than 10000 obligations") `isInfixOf`)
    within 60 (l4 ["lts", doublingFixture, "--max-memory", "500"]) \ (_, sout, _) ->
      sout `shouldSatisfy` ("more than 10000 obligations were open at once" `isInfixOf`)
    forM_ ["0", "1048577", "2.5", "none"] \ n -> do
      (code, _, serr) <- l4 ["lts", doublingFixture, "--max-memory", n]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` (("--max-memory must be a whole number of megabytes from 1 to 1048576, not " <> n) `isInfixOf`)

  it "reads the clock of a trace whose last stamp is a computed date, not as 0" do
    (code, sout, _) <- l4 ["lts", promissoryFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("after 12 events, the clock stands at 740015" `isInfixOf`)

  -- A REFUSE the evaluator reaches is a designed outcome, not an error: the
  -- list says so with the reason, as every surface that runs a trace does.
  it "shows a REFUSE the evaluator reaches as a standing that could not be worked out, with its reason, and exits 0" do
    (code, sout, serr) <- l4 ["lts", refuseFixture]
    code `shouldBe` ExitSuccess
    serr `shouldBe` ""
    -- the trace that reaches it: no standing, and the refusal's own words
    sout `shouldSatisfy` ("Standing: could not be worked out — The model refuses to answer:" `isInfixOf`)
    sout `shouldSatisfy` ("the lease does not say what follows payment" `isInfixOf`)
    -- the trace that has not: the act that would reach it is one that could not be tried
    sout `shouldSatisfy` ("What could not be tried:" `isInfixOf`)
    sout `shouldSatisfy` ("Tenant does `pay rent` now (at 0) — The model refuses to answer:" `isInfixOf`)
    (jcode, json) <- jsonRun run ["lts", "--json", refuseFixture]
    jcode `shouldBe` ExitSuccess
    case json of
      Array rs | (r : _) <- toList rs -> do
        (field "standing" r >>= stringAt "status") `shouldBe` Just "notEvaluated"
        (field "standing" r >>= stringAt "why") `shouldSatisfy` maybe False ("the lease does not say what follows payment" `isInfixOf`)
      other -> expectationFailure ("expected an array of reports, got " <> show other)

  -- An act is tried by the party the list has read, and the list reads the party
  -- as the rule writes it: it does not work the party out from the run first. So
  -- a party that reads an input or a WHERE name leaves its act untried, and says
  -- so, and any other party is listed as written. (Main's list works the party
  -- out before it names the act; this branch keeps the older reading.) The clock
  -- is pinned, because one party reads it.
  it "lists an act by a party as written, and says why it cannot try one whose party reads an input" do
    let pinned = ["--fixed-now", "2026-01-01T00:00:00Z", partyInputFixture]
    (code, sout, _) <- l4 ("lts" : pinned)
    code `shouldBe` ExitSuccess
    sout `shouldNotSatisfy` ("Internal error" `isInfixOf`)
    sout `shouldNotSatisfy` ("is not in scope" `isInfixOf`)
    sout `shouldNotSatisfy` ("what-if" `isInfixOf`)
    length (filter ("What would discharge it" `isInfixOf`) (lines sout)) `shouldBe` 18
    sout `shouldSatisfy` ("the party reads `agent for`, a name the rule defines with WHERE or LET, which the contract has not worked out yet, so the act cannot be tried here" `isInfixOf`)
    sout `shouldSatisfy` ("the party reads `borrower`, an input of the rule, which the contract has not worked out yet, so the act cannot be tried here" `isInfixOf`)
    sout `shouldSatisfy` ("the party reads `f`, an input of the rule, which the contract has not worked out yet, so the act cannot be tried here" `isInfixOf`)
    sout `shouldSatisfy` ("Division by zero in the operation" `isInfixOf`)
    sout `shouldSatisfy` ("Trying to check equality on types that do not support it" `isInfixOf`)
    (jcode, json) <- jsonRun run ("lts" : "--json" : pinned)
    jcode `shouldBe` ExitSuccess
    case json of
      Array reports -> do
        let rs = toList reports
        map (length . arrayAt "discharging") rs `shouldBe` [1, 1, 1, 1, 1, 1, 1, 0, 1, 1, 1, 0, 0, 0, 1, 1, 1, 0, 1, 1, 1, 1, 0, 1]
        map (length . arrayAt "advancing") rs `shouldBe` [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        -- an untried tick is counted as well as an untried act
        map (length . arrayAt "untried") rs `shouldBe` [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 2, 0, 0, 0, 1, 0, 1, 1, 0, 1, 0]
        [ party | r <- rs, d <- arrayAt "discharging" r, Just party <- [stringAt "party" d] ]
          `shouldBe`
            [ "alice", "alice", "Person OF \"Ada\"", "Person OF \"Alice\"", "Person OF \"Bea\""
            , "`agent of` OF alice", "bank", "alice", "bank", "Acct OF 2"
            , "Booking OF (DATE_FROM_DMY OF 1, 1, 2000), (TIME_FROM_HMS OF 9, 30, 0)", "Team OF (upto OF 250)"
            , "DATETIME_FROM_DTZ OF (DATE_FROM_DMY OF 1, 1, 2000), (TIME_FROM_HMS OF 9, 0, 0), \"Asia/Singapore\""
            , "IF (TODAY EQUALS (DATE_FROM_DMY OF 31, 12, 2025)) THEN alice ELSE bank", "bank", "alice"
            , "Meeting OF \"kickoff\", (DATETIME_FROM_DTZ OF (DATE_FROM_DMY OF 1, 1, 2000), (TIME_FROM_HMS OF 9, 0, 0), \"Asia/Singapore\")"
            , "Stamp OF (DATE_FROM_DMY OF 1, 1, 2000), (TIME_FROM_SERIAL OF 1)"
            ]
        [ party | r <- rs, d <- arrayAt "advancing" r, Just ev <- [field "event" d], Just party <- [stringAt "party" ev] ]
          `shouldBe` ["alice", "bank"]
      other -> expectationFailure ("expected an array, got " <> show other)

  -- A rule of an imported file has the imported file's environment, which holds
  -- neither the zone's name (`PST`, of the timezone library) nor the names of the
  -- file that declares the zone. The zone is applied where the module run applies
  -- it, and a party that does not read the clock is worked out under it too.
  it "tries a party under a time zone that the file names, for a rule of an imported file" do
    (code, sout, _) <- l4 ["lts", "--fixed-now", "2026-01-01T00:00:00Z", zoneFixture]
    code `shouldBe` ExitSuccess
    sout `shouldNotSatisfy` ("TIMEZONE IS must be" `isInfixOf`)
    sout `shouldNotSatisfy` ("What could not be tried:" `isInfixOf`)
    -- the bare party, and the party that reads TODAY, which is listed as written
    -- and is alice, since it is 31 December in Los Angeles at that time
    length (filter ("does repay OF 5 now (at 0) → fulfilled" `isInfixOf`) (lines sout)) `shouldBe` 2
    length (filter ("alice is in breach" `isInfixOf`) (lines sout)) `shouldBe` 2

  -- A party that takes many calls to work out stops the trial of its act at the
  -- evaluator's limit on nested calls, which `JL4_MAX_FRAME_DEPTH` sets. `l4 lts`
  -- has no time limit, for the party or for the replays, so none is tested.
  it "stops a trial at the evaluator's limit on nested calls, and says so" do
    (code, sout, _) <- l4 ["lts", partyLimitFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("does repay OF 5 now (at 0) → fulfilled" `isInfixOf`)
    parent <- getEnvironment
    (lcode, lout, _) <- run (Just (("JL4_MAX_FRAME_DEPTH", "300") : filter ((/= "JL4_MAX_FRAME_DEPTH") . fst) parent)) ["lts", partyLimitFixture]
    lcode `shouldBe` ExitSuccess
    lout `shouldNotSatisfy` ("What would discharge it" `isInfixOf`)
    lout `shouldSatisfy` ("Stack overflow" `isInfixOf`)
    lout `shouldSatisfy` ("Recursion depth of 300" `isInfixOf`)

  it "--contract exits 1, and says so, for a name that is no rule" do
    (code, _, serr) <- l4 ["lts", "--contract", "nothing", obligationFixture]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("--contract: no rule named `nothing` that takes no inputs" `isInfixOf`)

  it "exits 1 for a file that does not type-check, naming what it left out" do
    (code, sout, serr) <- l4 ["lts", typeErrorFixture]
    code `shouldBe` ExitFailure 1
    sout `shouldSatisfy` ("left out: " `isInfixOf`)
    serr `shouldSatisfy` ("could not be checked in full" `isInfixOf`)

  it "says there is nothing to do, and exits 0, for a file with no #TRACE" do
    (code, sout, _) <- l4 ["lts", noTraceFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("Nothing to list: the file has no #TRACE directive." `isPrefixOf`)
    sout `shouldSatisfy` ("give --all to list every contract as it stands before anything has happened" `isInfixOf`)

  -- A contract in progress is followed further: whether it can still be
  -- fulfilled, and what makes that impossible.
  it "looks further ahead, over as many situations as --ahead says" do
    (code, sout, _) <- l4 ["lts", "--all", aheadFixture]
    code `shouldBe` ExitSuccess
    [ line | line <- lines sout, any (`isInfixOf` line) ["it can end", "it ends in breach", "it can only end", "no way to end"] ] `shouldBe`
      [ "    - whatever anyone does or leaves undone, it ends in breach (by Alice)"
      , "    - it can end fulfilled: Alice does pay now (at 0), then Bob does deliver now (at 0)"
      , "    - once nothing happens by 5 (the clock reaches 6), it can only end in breach"
      , "    - no way to end fulfilled was found in 40 situations, each act tried once, as early as it can be done" ]
    (_, fewer, _) <- l4 ["lts", "--all", "--ahead", "7", aheadFixture]
    fewer `shouldSatisfy` ("was found in 7 situations" `isInfixOf`)
    (_, none, _) <- l4 ["lts", "--all", "--ahead", "0", aheadFixture]
    none `shouldNotSatisfy` ("Looking further ahead" `isInfixOf`)
    (bad, _, serr) <- l4 ["lts", "--ahead", "-1", aheadFixture]
    bad `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("--ahead must be a whole number that is 0 or more" `isInfixOf`)
    (_, listed) <- jsonRun run ["lts", "--json", "--all", aheadFixture]
    case listed of
      Array reports -> [ field "alwaysBreached" =<< field "ahead" r | r <- toList reports ] `shouldBe` map (Just . Bool) [True, False, False]
      other -> expectationFailure ("expected an array, got " <> show other)

  -- With --all, a contract needs no #TRACE: it is listed from its outset, and
  -- one with inputs at values that are named.
  it "--all lists every contract with no #TRACE in the file" do
    (code, sout, _) <- l4 ["lts", "--all", contractsFixture]
    code `shouldBe` ExitSuccess
    forM_ ["`the sale`", "Seller MUST deliver", "`the loan` OF 0, Lender", "sample values"] \said -> sout `shouldSatisfy` (said `isInfixOf`)
    (_, listed) <- jsonRun run ["lts", "--json", "--all", contractsFixture]
    case listed of
      Array reports -> map (stringAt "contract") (toList reports) `shouldBe` [Just "`the sale`", Just "`the loan` OF 0, Lender"]
      other -> expectationFailure ("expected an array, got " <> show other)

  -- Neither is passed over, and no request is made for a contract nobody
  -- wrote a #TRACE of.
  it "--all lists the contracts it cannot try, says why, and makes no request" do
    (code, sout, _) <- l4 ["lts", "--all", notTriedFixture]
    code `shouldBe` ExitSuccess
    forM_ [ "`the yearly review` OF `the employee`", "there are no sample values for its inputs"
          , "`the order by post` OF", "This needs a request (POST), and no request is made here." ] \said ->
      sout `shouldSatisfy` (said `isInfixOf`)

  -- The address is one that nothing answers at, so a request that is made fails.
  it "--all makes no request for a #TRACE or a later step either, and a #TRACE without it makes its own" do
    (code, sout, _) <- l4 ["lts", "--all", requestsFixture]
    code `shouldBe` ExitSuccess
    sout `shouldNotSatisfy` ("Internal error" `isInfixOf`)
    forM_ ["`the order` OF \"Main Street 1\"", "Ann MUST pay", "Ann does pay now (at 0) — This needs a request (FETCH), and no request is made here."] \said ->
      sout `shouldSatisfy` (said `isInfixOf`)
    (_, own, _) <- l4 ["lts", requestsFixture]
    own `shouldNotSatisfy` ("no request is made here" `isInfixOf`)
