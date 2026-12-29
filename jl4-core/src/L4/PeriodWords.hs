-- | The words of the @periods@ library that count a period (Time Units U1),
-- in the spelling a call resolves to, and the unit each counts. Kept in one
-- place for the passes that read a period off the syntax rather than off the
-- label text: the type checker's refusal of a count that cannot be one
-- ('L4.TypeCheck.writtenCount') and the state graph's reading of a deadline
-- ('L4.StateGraph.calendarPeriodOf'). A word added to the library is added
-- here, and both see it.
module L4.PeriodWords (periodWords) where

import Base
import qualified Base.Text as Text

-- | Each word of the periods library, singular or plural, and the unit it
-- counts. The singular is the library's alias for the plural
-- (@n \`day\` MEANS n \`days\`@), so the call resolves to its own name,
-- @_ day@, and must be listed here too, or it gets no timer and a note that
-- blames its unit; so must @calendar days@ and @calendar day@, the aliases of
-- @days@ (card PW2, 2026-12-04).
periodWords :: [(Text, Text)]
periodWords =
  [ (w, plural) | plural <- ["days", "weeks", "months", "years"], w <- [plural, Text.dropEnd 1 plural] ]
    <> [("calendar days", "days"), ("calendar day", "days")]
