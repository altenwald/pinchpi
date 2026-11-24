-module(pinchpi_phpt_tests).

-include_lib("eunit/include/eunit.hrl").

phpt_suite_test_() ->
    Files = lists:sort(filelib:wildcard("test/phpt/*.phpt")),
    ?assertMatch([_ | _], Files),
    [{filename:basename(F), fun() -> run_phpt(F) end} || F <- Files].

run_phpt(Path) ->
    {ok, Bin} = file:read_file(Path),
    Sections = parse_phpt(Bin),
    Title = maps:get(<<"TEST">>, Sections),
    Code = maps:get(<<"FILE">>, Sections),
    Expected = trim_trailing_nl(maps:get(<<"EXPECT">>, Sections)),
    {ok, Out, _Res} = pinchpi_eval:run(Code),
    ?assertEqual({Title, Expected}, {Title, trim_trailing_nl(Out)}).

parse_phpt(Bin) ->
    Lines = binary:split(binary:replace(Bin, <<"\r\n">>, <<"\n">>, [global]), <<"\n">>, [global]),
    parse_sections(Lines, undefined, [], #{}).

parse_sections([], undefined, _Buf, Acc) ->
    Acc;
parse_sections([], CurKey, Buf, Acc) ->
    Acc#{CurKey => iolist_to_binary(lists:join(<<"\n">>, lists:reverse(Buf)))};
parse_sections([<<"--", Rest/binary>> | T], CurKey, Buf, Acc) ->
    case binary:split(Rest, <<"--">>) of
        [Key, <<>>] when byte_size(Key) > 0 ->
            Acc1 =
                case CurKey of
                    undefined -> Acc;
                    _ -> Acc#{CurKey => iolist_to_binary(lists:join(<<"\n">>, lists:reverse(Buf)))}
                end,
            parse_sections(T, Key, [], Acc1);
        _ ->
            parse_sections(T, CurKey, [<<"--", Rest/binary>> | Buf], Acc)
    end;
parse_sections([Line | T], CurKey, Buf, Acc) ->
    parse_sections(T, CurKey, [Line | Buf], Acc).

trim_trailing_nl(Bin) ->
    string:trim(Bin, trailing, "\n").
