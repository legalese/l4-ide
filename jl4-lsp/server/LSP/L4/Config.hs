module LSP.L4.Config where

import qualified Data.Aeson as J
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.Aeson.Text as J
import Data.Text (Text)
import qualified Data.Text.Lazy as LazyText
import qualified GHC.Generics as GHC

-- | Server-side configuration: what the server reads of the client's @jl4@
-- settings.
-- Note: Settings like 'serverExecutablePath' are client-side only (used by
-- VS Code to know which binary to launch) and should NOT be included here.
-- Including client-side settings causes unnecessary build session restarts
-- when VS Code sends configuration updates.
newtype Config = Config
    { proveSolver :: Text
      -- ^ @jl4.prove.solver@: the solver that proves an @#ASSERT@ in the editor,
      -- as written; which names there are is
      -- 'LSP.L4.Analysis.Prove.settingSolvers'\'s to say
    }
    deriving (Eq, GHC.Generic, Show)
    deriving anyclass (J.ToJSON)

defConfig :: Config
defConfig = Config { proveSolver = "default" }

-- | The configuration after the client sent this. Settings without @prove.solver@
-- are those of a reader who has not set it, or of an extension from before there
-- was one, so it is the default. What is no settings at all changes nothing: a
-- client may send null for "they have changed, ask me", and monaco sends @[null]@.
configFrom :: Config -> J.Value -> Config
configFrom before = \case
  J.Object settings -> case KeyMap.lookup "prove" settings of
    Just (J.Object prove) -> case KeyMap.lookup "solver" prove of
      Just (J.String name) -> Config name
      Just J.Null -> defConfig
      Just other -> Config (LazyText.toStrict (J.encodeToLazyText other))
      Nothing -> defConfig
    _ -> defConfig
  _ -> before
