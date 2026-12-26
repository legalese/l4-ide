-- | The bytes @l4@ writes itself, instead of through a handle's text output
-- ('hPutLines' in "L4.Cli.Common").
--
-- On Windows the standard handles write each newline as CR LF, and so must
-- what @l4@ writes as bytes. These examples ask for CR LF by name, so they say
-- the same on every platform.
module CliTest.OutputBytes (spec) where

import qualified Data.ByteString as BS
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.IO (Newline (..))
import Test.Hspec

import L4.Cli.Common (encodeLines)

spec :: Spec
spec = describe "encodeLines" $ do
  it "writes each newline as CR LF for CRLF, inside a line and after it" $
    encodeLines CRLF ["a\nb", "", "\252"] `shouldBe` TE.encodeUtf8 "a\r\nb\r\n\r\n\252\r\n"

  it "writes each newline as LF for LF" $
    encodeLines LF ["a\nb", "", "\252"] `shouldBe` TE.encodeUtf8 "a\nb\n\n\252\n"

  it "puts a CR before every LF of a long text" $ do
    let line = T.replicate 3001 "x"
        bytes = encodeLines CRLF (replicate 40 (T.intercalate "\n" (replicate 9 line)))
        lfs = BS.elemIndices 10 bytes
    length lfs `shouldBe` 40 * 9
    all (\i -> i > 0 && BS.index bytes (i - 1) == 13) lfs `shouldBe` True
