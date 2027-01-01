-- | The built-in functions that "L4.Analysis.Identity" takes to give the same
-- answer whenever they are asked.
module IdentitySpec (spec) where

import Base
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Test.Hspec

import L4.Analysis.Identity (steadyBuiltins)
import L4.Syntax (TermKind (..), Unique)
import L4.TypeCheck (CheckEntity (..))
import L4.TypeCheck.Environment

spec :: Spec
spec = describe "the built-in functions that give one answer all through a run" do
  it "are functions that a rule can name" $
    filter (not . named) (Set.toList steadyBuiltins) `shouldBe` []
  it "are none that read the clock, the zone, the record, the network or a type" $
    Set.toList (Set.intersection steadyBuiltins changing) `shouldBe` []
 where
  named :: Unique -> Bool
  named u = u `elem` concat (Map.elems initialEnvironment) && case Map.lookup u initialEntityInfo of
    Just (_, KnownTerm _ Computable) -> True
    _ -> False
  changing = Set.fromList
    [ todaySerialUnique, nowSerialUnique, currentTimeUnique, rulesEffectiveDateUnique, timezoneUnique
    , evalAsOfSystemTimeUnique, evalUnderValidTimeUnique, evalUnderRulesEffectiveAtUnique, evalUnderRulesEncodedAtUnique
    , everBetweenUnique, alwaysBetweenUnique, whenLastUnique, whenNextUnique, valueAtUnique
    , fetchUnique, postUnique, envUnique, jsonEncodeUnique, jsonDecodeUnique, evalContractUnique, waitUntilUnique
    , toDatetimeUnique, datetimeFromTextUnique, datetimeFromTextInZoneUnique, datetimeFromDTZUnique, datetimeInTzUnique ]
