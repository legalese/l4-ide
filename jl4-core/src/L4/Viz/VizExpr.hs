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
  , IRExpr(..)
  , MemberPhrase(..)
  , ConsiderArm(..)
  , ArmGuard(..)
  , irExceeds
  , withExpansion
  , expansionOfLeaf
  , leafUnique
  , boxUniques
  , InertContext(..)
  , Name(..)
  , ID(..)
  , UBoolValue(..)
  , Unique
  ) where

import Base
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Types as Aeson
import Data.Aeson ((.=), (.:), (.:?))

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
  , simplifies :: Maybe Bool
    -- ^ Whether the other "Simplified" setting would draw the rule
    -- differently, when the server has checked: the editor offers the
    -- switch only then.
  }
  deriving stock (Show, Generic, Eq)

instance Aeson.ToJSON RenderAsLadderInfo where
  toJSON r = Aeson.object $
    ["verDocId" .= r.verDocId, "funDecl" .= r.funDecl]
      <> maybe [] (\b -> ["simplifies" .= b]) r.simplifies
instance Aeson.FromJSON RenderAsLadderInfo where
  parseJSON = Aeson.withObject "RenderAsLadderInfo" $ \o ->
    MkRenderAsLadderInfo <$> o .: "verDocId" <*> o .: "funDecl" <*> o .:? "simplifies"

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
  , fnHead :: Maybe Text
  -- ^ The DECIDE's head as written, its arguments in place
  -- (@a `is before` b@), on one line. Absent when it cannot be read
  -- back from the source.
  , fnLine :: Maybe Int
  -- ^ The line the DECIDE starts on (its GIVEN, when it has one), from 1,
  -- so the editor can show it.
  }
  deriving stock (Show, Eq, Generic)

instance Aeson.ToJSON FunDecl where
  toJSON f = Aeson.object $
    [ "$type" .= ("FunDecl" :: Text), "id" .= f.id
    , "name" .= f.fnName, "params" .= f.params, "body" .= f.body
    ] <> maybe [] (\h -> ["head" .= h]) f.fnHead
      <> maybe [] (\l -> ["line" .= l]) f.fnLine
instance Aeson.FromJSON FunDecl where
  parseJSON = Aeson.withObject "FunDecl" $ \o ->
    MkFunDecl <$> o .: "id" <*> o .: "name" <*> o .: "params" <*> o .: "body" <*> o .:? "head" <*> o .:? "line"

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
-- A call of a boolean rule of the module, a 'UBoolVar' or an 'App', may carry
-- an expansion: the rule's body with the call's arguments in place of its
-- parameters, drawn in the caller's drawing (fresh ids, the caller's atomIds),
-- so the editor can draw the call open. It is the JSON field @expansion@,
-- present only when there is one.
data IRExpr
  = And ID [IRExpr]
  | Or ID [IRExpr]
  | Not ID IRExpr
  | UBoolVar ID Name UBoolValue Bool Text (Maybe IRExpr) (Maybe MemberPhrase)
    -- ^ id name value canInline atomId expansion phrase
  | App ID Name [IRExpr] Text (Maybe IRExpr)
    -- ^ id fnName args atomId expansion
  | TrueE ID Name
  | FalseE ID Name
  | InertE ID Text InertContext            -- ^ id text context
  | Consider ID Text [ConsiderArm] [Text]
    -- ^ id, the scrutinee as written (empty for IF and BRANCH), the arms in
    -- source order, and the cases no arm covers (a pattern as the checker
    -- prints it, or OTHERWISE). The first arm that matches is the one taken.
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

-- | One arm of a 'Consider': a lane of the ladder.
data ConsiderArm = MkConsiderArm
  { id     :: ID
  , name   :: Maybe Name
    -- ^ the lane's atom, for a WHEN or OTHERWISE of a CONSIDER; 'Nothing' for
    -- an arm of IF or BRANCH, which its condition decides
  , atomId :: Maybe Text
  , guard  :: ArmGuard
  , binds  :: [Text]
    -- ^ the names the pattern introduces
  , covers :: [Text]
    -- ^ for an OTHERWISE, the constructors it stands for, when the
    -- scrutinee's type is known
  , body   :: IRExpr
  }
  deriving stock (Show, Eq, Generic)

-- | What selects an arm.
data ArmGuard
  = PatternGuard Text
    -- ^ a WHEN, its pattern as written
  | OtherwiseGuard Text
    -- ^ the last arm, with its keyword as written: OTHERWISE or ELSE
  | ConditionGuard IRExpr
    -- ^ an IF of IF or BRANCH
  deriving stock (Show, Eq, Generic)

instance Aeson.ToJSON ArmGuard where
  toJSON = \case
    PatternGuard p -> Aeson.object ["$type" .= ("Pattern" :: Text), "pattern" .= p]
    OtherwiseGuard k -> Aeson.object ["$type" .= ("Otherwise" :: Text), "keyword" .= k]
    ConditionGuard c -> Aeson.object ["$type" .= ("Condition" :: Text), "condition" .= c]

instance Aeson.FromJSON ArmGuard where
  parseJSON = Aeson.withObject "ArmGuard" $ \o -> do
    tag <- o .: "$type" :: Aeson.Parser Text
    case tag of
      "Pattern"   -> PatternGuard <$> o .: "pattern"
      "Otherwise" -> OtherwiseGuard <$> o .: "keyword"
      "Condition" -> ConditionGuard <$> o .: "condition"
      _ -> fail $ "Unknown ArmGuard $type: " <> show tag

instance Aeson.ToJSON ConsiderArm where
  toJSON a = Aeson.object
    [ "id" .= a.id, "name" .= a.name, "atomId" .= a.atomId, "guard" .= a.guard
    , "binds" .= a.binds, "covers" .= a.covers, "body" .= a.body
    ]

instance Aeson.FromJSON ConsiderArm where
  parseJSON = Aeson.withObject "ConsiderArm" $ \o ->
    MkConsiderArm
      <$> o .: "id" <*> o .: "name" <*> o .: "atomId" <*> o .: "guard"
      <*> o .: "binds" <*> o .: "covers" <*> o .: "body"

instance Aeson.ToJSON IRExpr where
  toJSON = \case
    And uid args -> Aeson.object ["$type" .= ("And" :: Text), "id" .= uid, "args" .= args]
    Or uid args -> Aeson.object ["$type" .= ("Or" :: Text), "id" .= uid, "args" .= args]
    Not uid negand -> Aeson.object ["$type" .= ("Not" :: Text), "id" .= uid, "negand" .= negand]
    UBoolVar uid name value canInline atomId expansion phrase -> Aeson.object $
      ["$type" .= ("UBoolVar" :: Text), "id" .= uid, "name" .= name, "value" .= value, "canInline" .= canInline, "atomId" .= atomId]
        <> expansionField expansion
        <> maybe [] (\p -> ["phrase" .= p]) phrase
    App uid fnName args atomId expansion -> Aeson.object $
      ["$type" .= ("App" :: Text), "id" .= uid, "fnName" .= fnName, "args" .= args, "atomId" .= atomId]
        <> expansionField expansion
    TrueE uid name -> Aeson.object ["$type" .= ("TrueE" :: Text), "id" .= uid, "name" .= name]
    FalseE uid name -> Aeson.object ["$type" .= ("FalseE" :: Text), "id" .= uid, "name" .= name]
    InertE uid txt ctx -> Aeson.object ["$type" .= ("InertE" :: Text), "id" .= uid, "text" .= txt, "context" .= ctx]
    Consider uid scrutinee arms missing -> Aeson.object
      ["$type" .= ("Consider" :: Text), "id" .= uid, "scrutinee" .= scrutinee, "arms" .= arms, "missing" .= missing]

instance Aeson.FromJSON IRExpr where
  parseJSON = Aeson.withObject "IRExpr" $ \o -> do
    tag <- o .: "$type" :: Aeson.Parser Text
    case tag of
      "And"      -> And <$> o .: "id" <*> o .: "args"
      "Or"       -> Or <$> o .: "id" <*> o .: "args"
      "Not"      -> Not <$> o .: "id" <*> o .: "negand"
      "UBoolVar" -> UBoolVar <$> o .: "id" <*> o .: "name" <*> o .: "value" <*> o .: "canInline" <*> o .: "atomId" <*> o .:? "expansion" <*> o .:? "phrase"
      "App"      -> App <$> o .: "id" <*> o .: "fnName" <*> o .: "args" <*> o .: "atomId" <*> o .:? "expansion"
      "TrueE"    -> TrueE <$> o .: "id" <*> o .: "name"
      "FalseE"   -> FalseE <$> o .: "id" <*> o .: "name"
      "InertE"   -> InertE <$> o .: "id" <*> o .: "text" <*> o .: "context"
      "Consider" -> Consider <$> o .: "id" <*> o .: "scrutinee" <*> o .: "arms" <*> o .: "missing"
      _ -> fail $ "Unknown IRExpr $type: " <> show tag

-- | The @expansion@ key, only when there is one: a drawing without expansions
-- is the JSON it was before they existed.
expansionField :: Maybe IRExpr -> [Aeson.Pair]
expansionField = maybe [] (\x -> ["expansion" .= x])

-- | The call with this expansion; any other node as it is.
withExpansion :: Maybe IRExpr -> IRExpr -> IRExpr
withExpansion x = \case
  UBoolVar uid name value canInline atomId _ phrase -> UBoolVar uid name value canInline atomId x phrase
  App uid fnName args atomId _ -> App uid fnName args atomId x
  e -> e

-- | A call's expansion, if it is drawn open.
expansionOfLeaf :: IRExpr -> Maybe IRExpr
expansionOfLeaf = \case
  UBoolVar _ _ _ _ _ x _ -> x
  App _ _ _ _ x -> x
  _ -> Nothing

-- | A box's unique.
leafUnique :: IRExpr -> Maybe Unique
leafUnique = \case
  UBoolVar _ name _ _ _ _ _ -> Just name.unique
  App _ name _ _ _ -> Just name.unique
  _ -> Nothing

-- | The uniques of the boxes and lanes drawn, calls drawn open read through
-- to what they are drawn as.
boxUniques :: IRExpr -> [Unique]
boxUniques = \case
  And _ es -> concatMap boxUniques es
  Or _ es -> concatMap boxUniques es
  Not _ e -> boxUniques e
  UBoolVar _ name _ _ _ x _ -> maybe [name.unique] boxUniques x
  App _ name args _ x -> maybe (name.unique : concatMap boxUniques args) boxUniques x
  TrueE {} -> []
  FalseE {} -> []
  InertE {} -> []
  Consider _ _ arms _ -> concat
    [ maybe [] (\ n -> [n.unique]) arm.name
      <> (case arm.guard of ConditionGuard c -> boxUniques c; _ -> [])
      <> boxUniques arm.body
    | arm <- arms ]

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

-- | Does the expression have more than this many nodes? Stops counting at the
-- budget, so it costs at most the budget however large the argument is. An
-- arm of a 'Consider' counts as a node of its own (its lane), besides its
-- condition and its body. A call's expansion is not counted: the rule's own
-- drawing is what the budgets that ask this are about.
irExceeds :: Int -> IRExpr -> Bool
irExceeds budget root = go (budget + 1) [root]
 where
  go :: Int -> [IRExpr] -> Bool
  go fuel _ | fuel <= 0 = True
  go _    []            = False
  go fuel (e : rest)    = go (fuel - 1 - lanes e) (children e <> rest)

  lanes :: IRExpr -> Int
  lanes = \case
    Consider _ _ arms _ -> length arms
    _                   -> 0

  children :: IRExpr -> [IRExpr]
  children = \case
    And _ args       -> args
    Or _ args        -> args
    Not _ negand     -> [negand]
    App _ _ args _ _ -> args
    UBoolVar{}       -> []
    TrueE{}          -> []
    FalseE{}         -> []
    InertE{}         -> []
    Consider _ _ arms _ ->
      concat [ [c | ConditionGuard c <- [arm.guard]] <> [arm.body] | arm <- arms ]
