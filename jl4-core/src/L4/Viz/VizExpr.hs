{-# OPTIONS_GHC -Wno-orphans #-}
-- | Visualization expression types for ladder diagram rendering.
--
-- These are the canonical type definitions used by both the WASM and LSP
-- visualization pipelines.  Serialization uses plain Aeson (no Autodocodec).
module L4.Viz.VizExpr
  ( -- * Main types
    RenderAsLadderInfo(..)
  , VersionedDocId(..)
  , FunDecl(..)
  , LeafRefusal(..)
  , IRExpr(..)
  , MemberPhrase(..)
  , irExceeds
  , refusalsIn
  , negateIR
  , InertContext(..)
  , Name(..)
  , ID(..)
  , UBoolValue(..)
  , Unique
    -- * TYPICALLY priors
  , boolPriorsFromBody
  , typicallyTrueWeight
  , typicallyFalseWeight
  ) where

import Base
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Types as Aeson
import Data.Aeson ((.!=), (.=), (.:), (.:?))
import qualified Data.IntMap.Strict as IntMap
import Data.IntMap.Strict (IntMap)
import qualified Data.IntSet as IntSet
import Data.IntSet (IntSet)
import qualified Data.Map.Strict as Map

-- | Versioned document identifier.
-- Serializes identically to LSP's VersionedTextDocumentIdentifier.
data VersionedDocId = MkVersionedDocId
  { uri     :: !Text
  , version :: !Int
  }
  deriving stock (Show, Generic, Eq)

instance Aeson.ToJSON VersionedDocId where
  toJSON v = Aeson.object ["uri" .= v.uri, "version" .= v.version]
instance Aeson.FromJSON VersionedDocId where
  parseJSON = Aeson.withObject "VersionedDocId" $ \o ->
    MkVersionedDocId <$> o .: "uri" <*> o .: "version"

-- | Information for rendering a function as a ladder diagram.
data RenderAsLadderInfo = MkRenderAsLadderInfo
  { verDocId :: VersionedDocId
  , funDecl  :: FunDecl
  }
  deriving stock (Show, Generic, Eq)

instance Aeson.ToJSON RenderAsLadderInfo where
  toJSON r = Aeson.object ["verDocId" .= r.verDocId, "funDecl" .= r.funDecl]
instance Aeson.FromJSON RenderAsLadderInfo where
  parseJSON = Aeson.withObject "RenderAsLadderInfo" $ \o ->
    MkRenderAsLadderInfo <$> o .: "verDocId" <*> o .: "funDecl"

type Unique = Int

-- | Name with unique identifier for equality checking.
data Name = MkName
  { unique :: Unique
  , label  :: Text
  }
  deriving stock (Show, Eq, Generic)

instance Aeson.ToJSON Name where
  toJSON n = Aeson.object ["unique" .= n.unique, "label" .= n.label]
instance Aeson.FromJSON Name where
  parseJSON = Aeson.withObject "Name" $ \o ->
    MkName <$> o .: "unique" <*> o .: "label"

-- | Function declaration for visualization.
data FunDecl = MkFunDecl
  { id     :: ID
  , fnName :: Name
  , params :: [Name]
  , body   :: IRExpr
  , refusals :: [LeafRefusal]
    -- ^ The leaves of 'body', and of the expansions in it, that evaluation can
    -- only refuse at, each once: a @REFUSE@, the name of a rule that always
    -- refuses, or a case that a @CONSIDER@ has no branch for, where evaluation
    -- stops ("L4.Viz.MissingCases"). Left off the wire when there are none, so a
    -- drawing without one is what it always was. A field of the decision and not
    -- of the leaf: a leaf is rebuilt field by field wherever a drawing is copied
    -- or renamed, and a list beside the tree is untouched by that.
  }
  deriving stock (Show, Eq, Generic)

-- | A leaf that evaluation can only refuse at: a @REFUSE@, the bare name of a rule
-- that always refuses, or a case that a @CONSIDER@ misses. It is named by its
-- @name.unique@, which every box of the leaf has in this drawing. (Not by its @atomId@, which is renamed when a
-- drawing is served under another name.)
data LeafRefusal = MkLeafRefusal
  { unique :: Unique
  , reason :: Text
    -- ^ what evaluation says when it refuses there
  }
  deriving stock (Show, Eq, Generic)

instance Aeson.ToJSON LeafRefusal where
  toJSON r = Aeson.object ["unique" .= r.unique, "reason" .= r.reason]
instance Aeson.FromJSON LeafRefusal where
  parseJSON = Aeson.withObject "LeafRefusal" $ \o ->
    MkLeafRefusal <$> o .: "unique" <*> o .: "reason"

instance Aeson.ToJSON FunDecl where
  toJSON f = Aeson.object $
    [ "$type" .= ("FunDecl" :: Text), "id" .= f.id
    , "name" .= f.fnName, "params" .= f.params, "body" .= f.body
    ]
      <> ["refusals" .= f.refusals | not (null f.refusals)]
instance Aeson.FromJSON FunDecl where
  parseJSON = Aeson.withObject "FunDecl" $ \o ->
    MkFunDecl <$> o .: "id" <*> o .: "name" <*> o .: "params" <*> o .: "body"
      <*> o .:? "refusals" .!= []

-- | 'refusals' of a drawing, from the leaves that were found to refuse while it was
-- made. A leaf can be made and then not drawn: the guard of a @BRANCH@ row whose
-- answer is FALSE, where no later row has another answer. Only a leaf that is in the
-- drawing is listed.
refusalsIn :: IRExpr -> IntMap Text -> [LeafRefusal]
refusalsIn drawing found =
  [MkLeafRefusal leaf why | (leaf, why) <- IntMap.toList (IntMap.restrictKeys found (leaves drawing))]
 where
  leaves :: IRExpr -> IntSet
  leaves = \case
    And _ xs -> foldMap leaves xs
    Or _ xs -> foldMap leaves xs
    Not _ x -> leaves x
    Implies _ p q _ -> leaves p <> leaves q
    App _ nm args _ expansion -> IntSet.insert nm.unique (foldMap leaves args <> foldMap leaves expansion)
    UBoolVar _ nm _ _ _ _ expansion _ -> IntSet.insert nm.unique (foldMap leaves expansion)
    TrueE{} -> mempty
    FalseE{} -> mempty
    InertE{} -> mempty

-- | InertContext indicates whether an Inert element is inside an AND or OR chain.
data InertContext = InertAnd | InertOr
  deriving stock (Show, Eq, Generic)

instance Aeson.ToJSON InertContext where
  toJSON InertAnd = Aeson.String "InertAnd"
  toJSON InertOr  = Aeson.String "InertOr"
instance Aeson.FromJSON InertContext where
  parseJSON = Aeson.withText "InertContext" $ \case
    "InertAnd" -> pure InertAnd
    "InertOr"  -> pure InertOr
    t -> fail $ "Unknown InertContext: " <> show t

-- | Intermediate representation for boolean expressions in the visualizer.
--
-- 'Implies' is the SEAM between a rule's scope and its requirement (ladder DESIGN
-- §25). It is deliberately NOT sugar for @Or [Not scope, requirement]@: that
-- expansion is truth-functionally perfect and shape-destroying, and it cannot
-- distinguish the two cases a reader most needs distinguished — a window the rule
-- never reached (N\/A) from one that complies. Both make @NOT P OR Q@ true. The
-- ladder therefore keeps the connective and draws it, with two sinks.
--
-- Consumers that only care about the Boolean FUNCTION (question ordering, BDD
-- compilation) are free to read it classically; consumers that draw a PICTURE are
-- not. See 'L4.Viz.Ladder.translateExpr', which peels the seam off before handing
-- either side to 'L4.Transform.simplify' (whose whole job is to eliminate it).
--
-- A call leaf — a 'UBoolVar' or 'App' that calls another boolean rule of the
-- module — may carry an @expansion@: the called rule's body with the call's
-- arguments put in place of its parameters, translated in the CALLER's context,
-- so an argument inlined from the call is the very leaf the caller would draw for
-- it, with the same @atomId@ (WHERE-INLINING-SPEC §10). It is an optional JSON
-- field, omitted when absent, so a client that does not know it reads the leaf
-- exactly as before.
data IRExpr
  = And ID [IRExpr]
  | Or ID [IRExpr]
  | Not ID IRExpr
  | Implies ID IRExpr IRExpr Text          -- ^ id scope requirement seam
  | UBoolVar ID Name UBoolValue Bool Text (Maybe Bool) (Maybe IRExpr) (Maybe MemberPhrase)
    -- ^ id name value canInline atomId typically expansion phrase
  | App ID Name [IRExpr] Text (Maybe IRExpr)
    -- ^ id fnName args atomId expansion
  | TrueE ID Name
  | FalseE ID Name
  | InertE ID Text InertContext            -- ^ id text context
  deriving stock (Show, Eq, Generic)

-- | A call of the prelude's @elem@, read as the phrase it is: the member, the
-- words the prelude gives it ("is one of") and the list, in the words the
-- source uses for them. A note on the call's box ('UBoolVar'), the JSON field
-- @phrase@, present only when there is one: the box is still the call, with
-- its own label and atom, and its answer is the call's. The viewer draws the
-- phrase in its place and never asks, evaluates or gives an id to what is in it.
-- Only the editor's drawing has it, not the ladder the service sends.
data MemberPhrase = MkMemberPhrase
  { member :: Text
    -- ^ the first argument as written, on one line
  , words  :: Text
    -- ^ the prelude's own words for the call
  , list   :: Maybe Text
    -- ^ the list as written, when it is named or worked out; not when it is
    -- written out in the call
  , items  :: Maybe [Text]
    -- ^ each item as written, when the list is written out, in the call or in
    -- the definition of the name it is given; not when it is worked out or
    -- an input
  }
  deriving stock (Show, Eq, Generic)

instance Aeson.ToJSON MemberPhrase where
  toJSON p = Aeson.object $
    ["member" .= p.member, "words" .= p.words]
      <> maybe [] (\l -> ["list" .= l]) p.list
      <> maybe [] (\is -> ["items" .= is]) p.items
instance Aeson.FromJSON MemberPhrase where
  parseJSON = Aeson.withObject "MemberPhrase" $ \o ->
    MkMemberPhrase <$> o .: "member" <*> o .: "words" <*> o .:? "list" <*> o .:? "items"

instance Aeson.ToJSON IRExpr where
  toJSON = \case
    And uid args -> Aeson.object ["$type" .= ("And" :: Text), "id" .= uid, "args" .= args]
    Or uid args -> Aeson.object ["$type" .= ("Or" :: Text), "id" .= uid, "args" .= args]
    Not uid negand -> Aeson.object ["$type" .= ("Not" :: Text), "id" .= uid, "negand" .= negand]
    Implies uid scope requirement seam -> Aeson.object
      ["$type" .= ("Implies" :: Text), "id" .= uid, "scope" .= scope, "requirement" .= requirement, "seam" .= seam]
    UBoolVar uid name value canInline atomId typically expansion phrase -> Aeson.object $
      ["$type" .= ("UBoolVar" :: Text), "id" .= uid, "name" .= name, "value" .= value, "canInline" .= canInline, "atomId" .= atomId, "typically" .= typically]
      <> expansionField expansion
      <> maybe [] (\p -> ["phrase" .= p]) phrase
    App uid fnName args atomId expansion -> Aeson.object $
      ["$type" .= ("App" :: Text), "id" .= uid, "fnName" .= fnName, "args" .= args, "atomId" .= atomId]
      <> expansionField expansion
    TrueE uid name -> Aeson.object ["$type" .= ("TrueE" :: Text), "id" .= uid, "name" .= name]
    FalseE uid name -> Aeson.object ["$type" .= ("FalseE" :: Text), "id" .= uid, "name" .= name]
    InertE uid txt ctx -> Aeson.object ["$type" .= ("InertE" :: Text), "id" .= uid, "text" .= txt, "context" .= ctx]

instance Aeson.FromJSON IRExpr where
  parseJSON = Aeson.withObject "IRExpr" $ \o -> do
    tag <- o .: "$type" :: Aeson.Parser Text
    case tag of
      "And"      -> And <$> o .: "id" <*> o .: "args"
      "Or"       -> Or <$> o .: "id" <*> o .: "args"
      "Not"      -> Not <$> o .: "id" <*> o .: "negand"
      "Implies"  -> Implies <$> o .: "id" <*> o .: "scope" <*> o .: "requirement" <*> (fromMaybe "IMPLIES" <$> o .:? "seam")
      "UBoolVar" -> UBoolVar <$> o .: "id" <*> o .: "name" <*> o .: "value" <*> o .: "canInline" <*> o .: "atomId" <*> o .:? "typically" <*> o .:? "expansion" <*> o .:? "phrase"
      "App"      -> App <$> o .: "id" <*> o .: "fnName" <*> o .: "args" <*> o .: "atomId" <*> o .:? "expansion"
      "TrueE"    -> TrueE <$> o .: "id" <*> o .: "name"
      "FalseE"   -> FalseE <$> o .: "id" <*> o .: "name"
      "InertE"   -> InertE <$> o .: "id" <*> o .: "text" <*> o .: "context"
      _ -> fail $ "Unknown IRExpr $type: " <> show tag

-- | The @expansion@ key, present only when there is one: an old client must see
-- exactly the object it saw before.
expansionField :: Maybe IRExpr -> [Aeson.Pair]
expansionField = maybe [] (\x -> ["expansion" .= x])

-- | Expression ID for tracking in the visualizer.
newtype ID = MkID { id :: Int }
  deriving newtype (Eq, Ord)
  deriving stock (Show, Generic)

instance Aeson.ToJSON ID where
  toJSON i = Aeson.object ["id" .= i.id]
instance Aeson.FromJSON ID where
  parseJSON = Aeson.withObject "ID" $ \o -> MkID <$> o .: "id"

-- | Three-valued boolean for user inputs (unknown until specified).
data UBoolValue = FalseV | TrueV | UnknownV
  deriving stock (Show, Eq, Generic)

instance Aeson.ToJSON UBoolValue where
  toJSON FalseV   = Aeson.String "FalseV"
  toJSON TrueV    = Aeson.String "TrueV"
  toJSON UnknownV = Aeson.String "UnknownV"
instance Aeson.FromJSON UBoolValue where
  parseJSON = Aeson.withText "UBoolValue" $ \case
    "FalseV"   -> pure FalseV
    "TrueV"    -> pure TrueV
    "UnknownV" -> pure UnknownV
    t -> fail $ "Unknown UBoolValue: " <> show t

-- | Soft prior weights for a boolean atom's @TYPICALLY@ presumption (question-
-- ordering spec §4 / §6.1): soft (0.9 / 0.1), not hard (1 / 0), so a presumed
-- atom sinks to the end of the ask-order yet is still asked if it would flip the
-- outcome. Kept identical to the TS @TYPICALLY_TRUE_WEIGHT@ / @TYPICALLY_FALSE_WEIGHT@.
typicallyTrueWeight, typicallyFalseWeight :: Double
typicallyTrueWeight = 0.9
typicallyFalseWeight = 0.1

-- | The single shared extraction on the Haskell side (question-ordering spec §8,
-- "build once"): walk a viz body and read each 'UBoolVar''s @typically@ field
-- into a per-atom prior @P(atom = TRUE)@, keyed by name unique. Only boolean
-- binders carry @typically@ (the ladder builder never sets it for numeric/string
-- defaults), so this simply trusts that field. Mirror of the TS @typicallyBridge@
-- weights. Absent atoms are prior-free (0.5) downstream.
boolPriorsFromBody :: IRExpr -> Map.Map Unique Double
boolPriorsFromBody = Map.fromList . go
 where
  go :: IRExpr -> [(Unique, Double)]
  go = \case
    UBoolVar _ nm _ _ _ (Just b) _ _ ->
      [(nm.unique, if b then typicallyTrueWeight else typicallyFalseWeight)]
    UBoolVar{} -> []
    And _ xs   -> concatMap go xs
    Or _ xs    -> concatMap go xs
    Not _ x    -> go x
    -- The seam is not a barrier: an atom's prior is a fact about the atom, and
    -- the atoms of a rule live on BOTH sides of the implication.
    Implies _ p q _ -> go p <> go q
    _          -> []

-- | The negation a lowering ADDS: a guard's failure on a later route, the scope of a
-- nested implication read as @NOT scope OR requirement@. If the operand is itself a
-- negation, the two cancel and the operand's negand is returned, so a guard written
-- @NOT x@ is drawn as @x@ where it fails, not as @NOT (NOT x)@. The 'ID' is used only
-- when a 'Not' is built.
--
-- This is the first equation of 'L4.Transform.neg', on the IR. It does not push the
-- negation further in (no De Morgan): the drawing keeps the shape of the source, and
-- 'L4.Transform.simplify' is the reader's opt-in for normal forms.
--
-- Use it only for negations the lowering introduces. A @NOT@ the author wrote is
-- translated as written, @NOT NOT x@ included.
negateIR :: ID -> IRExpr -> IRExpr
negateIR _ (Not _ negand) = negand
negateIR nid e            = Not nid e

-- | Does the expression have more than this many nodes? Stops counting at the
-- budget, so it costs at most the budget however large the argument is.
irExceeds :: Int -> IRExpr -> Bool
irExceeds budget root = go (budget + 1) [root]
 where
  go :: Int -> [IRExpr] -> Bool
  go fuel _ | fuel <= 0 = True
  go _    []            = False
  go fuel (e : rest)    = go (fuel - 1) (children e <> rest)

  children :: IRExpr -> [IRExpr]
  children = \case
    And _ args            -> args
    Or _ args             -> args
    Not _ negand          -> [negand]
    Implies _ scope req _ -> [scope, req]
    App _ _ args _ _      -> args
    UBoolVar{}            -> []
    TrueE{}               -> []
    FalseE{}              -> []
    InertE{}              -> []
