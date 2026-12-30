module L4.Evaluate.Operators where
import Base

data BinOp =
    BinOpPlus
  | BinOpMinus
  | BinOpTimes
  | BinOpDividedBy
  | BinOpModulo
  | BinOpCons
  | BinOpEquals
  | BinOpLeq
  | BinOpGeq
  | BinOpLt
  | BinOpGt
  | BinOpExponent        -- NUMBER → NUMBER → NUMBER (base ^ exponent)
  -- String binary operations
  | BinOpContains        -- STRING → STRING → BOOLEAN
  | BinOpStartsWith      -- STRING → STRING → BOOLEAN
  | BinOpEndsWith        -- STRING → STRING → BOOLEAN
  | BinOpIndexOf         -- STRING → STRING → NUMBER
  | BinOpSplit           -- STRING → STRING → LIST OF STRING
  | BinOpCharAt          -- STRING → NUMBER → STRING
  | BinOpDatetimeFromText -- STRING → STRING → MAYBE DATETIME (text, time zone)
  | BinOpTrunc           -- NUMBER → NUMBER → NUMBER (truncate with digits)
  | BinOpWhenLast        -- DATE → (DATE → BOOLEAN) → MAYBE DATE
  | BinOpWhenNext        -- DATE → (DATE → BOOLEAN) → MAYBE DATE
  | BinOpValueAt         -- DATE → (DATE → a) → a
  | BinOpDatetimeInTz    -- DATETIME → STRING → DATETIME (the same instant on another zone's clock)
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)
