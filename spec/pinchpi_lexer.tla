--------------------------- MODULE pinchpi_lexer ---------------------------
EXTENDS Naturals, Sequences

CONSTANTS MaxStack, MaxBraceDepth

VARIABLES stack, status

vars == <<stack, status>>

MInitial   == [kind |-> "initial", depth |-> 0]
MScripting == [kind |-> "scripting", depth |-> 0]
MDQuote    == [kind |-> "double_quote", depth |-> 0]
MHeredoc   == [kind |-> "heredoc", depth |-> 0]
MInterp(d) == [kind |-> "interp", depth |-> d]

IsInterp(m) == m.kind = "interp"

Mode ==
    {MInitial, MScripting, MDQuote, MHeredoc}
    \cup {MInterp(d) : d \in 0..MaxBraceDepth}

Top == Head(stack)

IsScriptingContext(m) ==
    m.kind = "scripting" \/ m.kind = "interp"

Init ==
    /\ stack = <<MInitial>>
    /\ status = "running"

OpenTag ==
    /\ status = "running"
    /\ Top = MInitial
    /\ Len(stack) < MaxStack
    /\ stack' = <<MScripting>> \o stack
    /\ UNCHANGED status

CloseTag ==
    /\ status = "running"
    /\ Top = MScripting
    /\ stack' = Tail(stack)
    /\ UNCHANGED status

OpenDQuoteInterp ==
    /\ status = "running"
    /\ IsScriptingContext(Top)
    /\ Len(stack) < MaxStack
    /\ stack' = <<MDQuote>> \o stack
    /\ UNCHANGED status

CloseDQuote ==
    /\ status = "running"
    /\ Top = MDQuote
    /\ stack' = Tail(stack)
    /\ UNCHANGED status

OpenHeredoc ==
    /\ status = "running"
    /\ IsScriptingContext(Top)
    /\ Len(stack) < MaxStack
    /\ stack' = <<MHeredoc>> \o stack
    /\ UNCHANGED status

CloseHeredoc ==
    /\ status = "running"
    /\ Top = MHeredoc
    /\ stack' = Tail(stack)
    /\ UNCHANGED status

OpenInterp ==
    /\ status = "running"
    /\ Top \in {MDQuote, MHeredoc}
    /\ Len(stack) < MaxStack
    /\ stack' = <<MInterp(0)>> \o stack
    /\ UNCHANGED status

OpenBrace ==
    /\ status = "running"
    /\ IsInterp(Top)
    /\ Top.depth < MaxBraceDepth
    /\ stack' = <<MInterp(Top.depth + 1)>> \o Tail(stack)
    /\ UNCHANGED status

CloseBrace ==
    /\ status = "running"
    /\ IsInterp(Top)
    /\ IF Top.depth = 0
       THEN stack' = Tail(stack)
       ELSE stack' = <<MInterp(Top.depth - 1)>> \o Tail(stack)
    /\ UNCHANGED status

Eof ==
    /\ status = "running"
    /\ UNCHANGED stack
    /\ IF Top \in {MInitial, MScripting}
       THEN status' = "done"
       ELSE IF \E i \in 1..Len(stack) : stack[i] = MHeredoc
            THEN status' = "err_unterminated_heredoc"
            ELSE status' = "err_unterminated_string"

DoneStutter ==
    /\ status /= "running"
    /\ UNCHANGED vars

Next ==
    \/ OpenTag
    \/ CloseTag
    \/ OpenDQuoteInterp
    \/ CloseDQuote
    \/ OpenHeredoc
    \/ CloseHeredoc
    \/ OpenInterp
    \/ OpenBrace
    \/ CloseBrace
    \/ Eof
    \/ DoneStutter

Spec == Init /\ [][Next]_vars

TypeInv ==
    /\ stack \in Seq(Mode)
    /\ Len(stack) >= 1
    /\ Len(stack) <= MaxStack
    /\ status \in {"running", "done", "err_unterminated_string", "err_unterminated_heredoc"}

StackStructureInv ==
    /\ stack[Len(stack)] = MInitial
    /\ \A i \in 1..(Len(stack) - 1) : stack[i] /= MInitial
    /\ \A i \in 1..Len(stack) :
        stack[i] = MScripting => (i < Len(stack) /\ stack[i + 1] = MInitial)
    /\ \A i \in 1..Len(stack) :
        IsInterp(stack[i]) =>
            (i < Len(stack) /\ stack[i + 1] \in {MDQuote, MHeredoc})
    /\ \A i \in 1..Len(stack) :
        stack[i] \in {MDQuote, MHeredoc} =>
            (i < Len(stack) /\ IsScriptingContext(stack[i + 1]))

DoneCleanInv ==
    status = "done" => Top \in {MInitial, MScripting}
=============================================================================
