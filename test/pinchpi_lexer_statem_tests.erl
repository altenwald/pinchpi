-module(pinchpi_lexer_statem_tests).

-behaviour(proper_statem).

-include_lib("proper/include/proper.hrl").
-include_lib("eunit/include/eunit.hrl").

-export([
    initial_state/0,
    command/1,
    precondition/2,
    next_state/3,
    postcondition/3,
    emit_and_tokenize/1
]).

-record(state, {
    stack = [initial] :: [term()],
    chunks = [] :: [binary()],
    status = running :: running | done
}).

lexer_statem_prop_test() ->
    ?assert(proper:quickcheck(prop_lexer_statem(), [{numtests, 250}, {to_file, user}])).

prop_lexer_statem() ->
    ?FORALL(Cmds, commands(?MODULE), run_prop_cmds(Cmds)).

run_prop_cmds(Cmds) ->
    {_History, State, Result} = run_commands(?MODULE, Cmds),
    Result =:= ok andalso stack_structure_inv(State#state.stack).

initial_state() ->
    #state{}.

command(#state{status = done}) ->
    {call, ?MODULE, emit_and_tokenize, [<<>>]};
command(#state{stack = [Top | _] = Stack, chunks = Chunks}) ->
    Input = iolist_to_binary(Chunks),
    Actions = available_actions(Top, length(Stack)),
    proper_types:oneof([mk_cmd(A, Input) || A <- Actions]).

mk_cmd(Action, Input) ->
    {call, ?MODULE, emit_and_tokenize, [{Action, Input}]}.

available_actions(initial, _Len) ->
    [open_tag, eof];
available_actions(scripting, Len) ->
    add_scripting_opens(Len, [close_tag, eof]);
available_actions({interp, D}, Len) ->
    Base =
        case D < 2 of
            true -> [open_brace, close_brace, eof];
            false -> [close_brace, eof]
        end,
    add_scripting_opens(Len, Base);
available_actions(double_quote, Len) ->
    add_interp_open(Len, [close_dquote, eof]);
available_actions({heredoc, _Label}, Len) ->
    add_interp_open(Len, [close_heredoc, eof]).

add_scripting_opens(Len, Acc) when Len < 6 ->
    [open_dquote, open_heredoc | Acc];
add_scripting_opens(_Len, Acc) ->
    Acc.

add_interp_open(Len, Acc) when Len < 6 ->
    [open_interp | Acc];
add_interp_open(_Len, Acc) ->
    Acc.

precondition(#state{status = done}, {call, _, emit_and_tokenize, [<<>>]}) ->
    true;
precondition(
    #state{status = running, stack = [Top | _]}, {call, _, emit_and_tokenize, [{Action, _}]}
) ->
    action_allowed(Action, Top);
precondition(_, _) ->
    false.

action_allowed(open_tag, initial) -> true;
action_allowed(close_tag, scripting) -> true;
action_allowed(open_dquote, Top) -> is_scripting_ctx(Top);
action_allowed(open_heredoc, Top) -> is_scripting_ctx(Top);
action_allowed(close_dquote, double_quote) -> true;
action_allowed(close_heredoc, {heredoc, _}) -> true;
action_allowed(open_interp, double_quote) -> true;
action_allowed(open_interp, {heredoc, _}) -> true;
action_allowed(open_brace, {interp, _}) -> true;
action_allowed(close_brace, {interp, _}) -> true;
action_allowed(eof, _) -> true;
action_allowed(_, _) -> false.

next_state(#state{status = done} = S, _Res, _) ->
    S;
next_state(#state{stack = Stack, chunks = Chunks} = S, _Res, {call, _, _, [{Action, _}]}) ->
    case Action of
        eof ->
            S#state{status = done};
        _ ->
            {NewStack, Chunk} = step_model(Action, Stack),
            S#state{stack = NewStack, chunks = Chunks ++ [Chunk]}
    end.

step_model(open_tag, Stack) ->
    {[scripting | Stack], <<"<?php ">>};
step_model(close_tag, [_ | Rest]) ->
    {Rest, <<" ?> ">>};
step_model(open_dquote, Stack) ->
    {[double_quote | Stack], <<"\"hi ">>};
step_model(close_dquote, [_ | Rest]) ->
    {Rest, <<"\"">>};
step_model(open_heredoc, Stack) ->
    Label = list_to_binary("EOF_" ++ integer_to_list(length(Stack))),
    {[{heredoc, Label} | Stack], <<"<<<", Label/binary, "\nhi ">>};
step_model(close_heredoc, [{heredoc, Label} | Rest]) ->
    {Rest, <<"\n", Label/binary, "\n">>};
step_model(open_interp, Stack) ->
    {[{interp, 0} | Stack], <<"{$x">>};
step_model(open_brace, [{interp, D} | Rest]) ->
    {[{interp, D + 1} | Rest], <<"{">>};
step_model(close_brace, [{interp, 0} | Rest]) ->
    {Rest, <<"}">>};
step_model(close_brace, [{interp, D} | Rest]) ->
    {[{interp, D - 1} | Rest], <<"}">>}.

postcondition(#state{status = done}, _, _) ->
    true;
postcondition(#state{stack = Stack}, {call, _, _, [{eof, _}]}, Res) ->
    stack_structure_inv(Stack) andalso expected_eof_result(Stack, Res);
postcondition(#state{stack = Stack}, {call, _, _, [{Action, _}]}, _Res) ->
    {NewStack, _} = step_model(Action, Stack),
    stack_structure_inv(NewStack).

expected_eof_result([initial | _], {ok, _}) ->
    true;
expected_eof_result([scripting | _], {ok, _}) ->
    true;
expected_eof_result(Stack, Res) ->
    case innermost_unclosed(Stack) of
        heredoc -> matches_unterminated_heredoc(Res);
        double_quote -> matches_unterminated_string(Res)
    end.

matches_unterminated_heredoc({error, {unterminated_heredoc, _, _}}) -> true;
matches_unterminated_heredoc(_) -> false.

matches_unterminated_string({error, {unterminated_string, _}}) -> true;
matches_unterminated_string(_) -> false.

innermost_unclosed([double_quote | _]) -> double_quote;
innermost_unclosed([{heredoc, _} | _]) -> heredoc;
innermost_unclosed([_ | Rest]) -> innermost_unclosed(Rest).

emit_and_tokenize(<<>>) ->
    ok;
emit_and_tokenize({eof, Input}) ->
    pinchpi_lexer:tokenize(Input);
emit_and_tokenize({_Action, _Input}) ->
    ok.

is_scripting_ctx(scripting) -> true;
is_scripting_ctx({interp, _}) -> true;
is_scripting_ctx(_) -> false.

stack_structure_inv(Stack) ->
    lists:last(Stack) =:= initial andalso check_pairs(Stack).

check_pairs([initial]) ->
    true;
check_pairs([scripting, initial]) ->
    true;
check_pairs([{interp, _}, Next | Rest]) ->
    (Next =:= double_quote orelse is_heredoc(Next)) andalso check_pairs([Next | Rest]);
check_pairs([Top, Next | Rest]) when Top =:= double_quote ->
    is_scripting_ctx(Next) andalso check_pairs([Next | Rest]);
check_pairs([{heredoc, _}, Next | Rest]) ->
    is_scripting_ctx(Next) andalso check_pairs([Next | Rest]);
check_pairs(_) ->
    false.

is_heredoc({heredoc, _}) -> true;
is_heredoc(_) -> false.
