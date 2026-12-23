-- | The program @jl4-lsp@. Its code is a library, because @l4 lsp@ is the same
-- server.
module Main (main) where

import LSP.L4.Server (lspMain)

main :: IO ()
main = lspMain
