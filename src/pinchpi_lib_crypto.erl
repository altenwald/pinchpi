-module(pinchpi_lib_crypto).

-export([dispatch/2, hash_bytes/3]).

-spec dispatch(binary(), [term()]) -> {ok, term()} | error.
dispatch(<<"md5">>, [Data]) when is_binary(Data) ->
    {ok, hex_digest(crypto:hash(md5, Data))};
dispatch(<<"md5">>, [Data, Raw]) when is_binary(Data) ->
    {ok, maybe_raw(crypto:hash(md5, Data), Raw)};
dispatch(<<"sha1">>, [Data]) when is_binary(Data) ->
    {ok, hex_digest(crypto:hash(sha, Data))};
dispatch(<<"sha1">>, [Data, Raw]) when is_binary(Data) ->
    {ok, maybe_raw(crypto:hash(sha, Data), Raw)};
dispatch(<<"crc32">>, [Data]) when is_binary(Data) ->
    {ok, erlang:crc32(Data)};
dispatch(<<"hash">>, [Algo, Data | Rest]) when is_binary(Algo) andalso is_binary(Data) ->
    Raw = opt_bool(Rest),
    case map_algo(Algo) of
        {ok, ErlAlgo} -> {ok, maybe_raw(crypto:hash(ErlAlgo, Data), Raw)};
        error -> {ok, false}
    end;
dispatch(<<"hash_hmac">>, [Algo, Data, Key | Rest]) when
    is_binary(Algo) andalso is_binary(Data) andalso is_binary(Key)
->
    Raw = opt_bool(Rest),
    case map_algo(Algo) of
        {ok, ErlAlgo} -> {ok, maybe_raw(crypto:mac(hmac, ErlAlgo, Key, Data), Raw)};
        error -> {ok, false}
    end;
dispatch(<<"hash_equals">>, [Known, User]) when is_binary(Known) andalso is_binary(User) ->
    {ok, byte_size(Known) =:= byte_size(User) andalso const_eq(Known, User, 0) =:= 0};
dispatch(<<"hash_equals">>, _) ->
    {ok, false};
dispatch(<<"hash_init">>, [Algo | Rest]) when is_binary(Algo) ->
    case map_algo(Algo) of
        {ok, ErlAlgo} ->
            Flags =
                case Rest of
                    [F | _] when is_integer(F) -> F;
                    _ -> 0
                end,
            Key =
                case Rest of
                    [_, K | _] when is_binary(K) -> K;
                    _ -> <<>>
                end,
            State =
                case Flags of
                    1 -> {hmac, ErlAlgo, crypto:mac_init(hmac, ErlAlgo, Key)};
                    _ -> {hash, ErlAlgo, crypto:hash_init(ErlAlgo)}
                end,
            Id = erlang:unique_integer([positive]),
            erlang:put({pinchpi_hash_ctx, Id}, State),
            {ok, pinchpi_struct:runtime(resource, #{type => hash_context, handle => Id})};
        error ->
            {ok, false}
    end;
dispatch(<<"hash_update">>, [#{type := hash_context, handle := Id}, Data]) when is_binary(Data) ->
    case erlang:get({pinchpi_hash_ctx, Id}) of
        {hash, Algo, S} ->
            erlang:put({pinchpi_hash_ctx, Id}, {hash, Algo, crypto:hash_update(S, Data)}),
            {ok, true};
        {hmac, Algo, S} ->
            erlang:put({pinchpi_hash_ctx, Id}, {hmac, Algo, crypto:mac_update(S, Data)}),
            {ok, true};
        _ ->
            {ok, false}
    end;
dispatch(<<"hash_final">>, [#{type := hash_context, handle := Id} | Rest]) ->
    Raw = opt_bool(Rest),
    case erlang:erase({pinchpi_hash_ctx, Id}) of
        {hash, _Algo, S} -> {ok, maybe_raw(crypto:hash_final(S), Raw)};
        {hmac, _Algo, S} -> {ok, maybe_raw(crypto:mac_final(S), Raw)};
        _ -> {ok, false}
    end;
dispatch(<<"hash_algos">>, []) ->
    {ok, algo_list()};
dispatch(<<"hash_hmac_algos">>, []) ->
    {ok, algo_list()};
dispatch(<<"random_bytes">>, [Len]) when is_integer(Len) andalso Len >= 1 ->
    {ok, crypto:strong_rand_bytes(Len)};
dispatch(<<"random_int">>, [Min, Max]) when is_integer(Min) andalso is_integer(Max) ->
    {ok, rand_range(Min, Max)};
dispatch(<<"mt_rand">>, []) ->
    {ok, rand:uniform(2147483647) - 1};
dispatch(<<"mt_rand">>, [Min, Max]) when is_integer(Min) andalso is_integer(Max) ->
    {ok, rand_range(Min, Max)};
dispatch(<<"rand">>, []) ->
    {ok, rand:uniform(2147483647) - 1};
dispatch(<<"rand">>, [Min, Max]) when is_integer(Min) andalso is_integer(Max) ->
    {ok, rand_range(Min, Max)};
dispatch(<<"password_hash">>, [Pass, _Algo | _]) when is_binary(Pass) ->
    Salt = hex_digest(crypto:strong_rand_bytes(8)),
    Digest = hex_digest(crypto:hash(sha256, <<Salt/binary, ":", Pass/binary>>)),
    {ok, <<"$pinchpi$", Salt/binary, "$", Digest/binary>>};
dispatch(<<"password_verify">>, [Pass, Hash]) when is_binary(Pass) andalso is_binary(Hash) ->
    {ok, verify_pass(Pass, Hash)};
dispatch(<<"password_needs_rehash">>, [Hash, _Algo | _]) when is_binary(Hash) ->
    {ok, binary:match(Hash, <<"$pinchpi$">>) =:= nomatch};
dispatch(<<"crypt">>, [Pass, Salt]) when is_binary(Pass) andalso is_binary(Salt) ->
    Digest = hex_digest(crypto:hash(sha256, <<Salt/binary, ":", Pass/binary>>)),
    {ok, <<Salt/binary, (binary:part(Digest, 0, 22))/binary>>};
dispatch(_, _) ->
    error.

hash_bytes(Algo, Bin, Rest) ->
    case map_algo(Algo) of
        {ok, ErlAlgo} -> maybe_raw(crypto:hash(ErlAlgo, Bin), opt_bool(Rest));
        error -> false
    end.

verify_pass(Pass, <<"$pinchpi$", Rest/binary>>) ->
    case binary:split(Rest, <<"$">>) of
        [Salt, Expected] ->
            Actual = hex_digest(crypto:hash(sha256, <<Salt/binary, ":", Pass/binary>>)),
            const_eq(Actual, Expected, 0) =:= 0;
        _ ->
            false
    end;
verify_pass(_, _) ->
    false.

opt_bool([true | _]) -> true;
opt_bool([1 | _]) -> true;
opt_bool(_) -> false.

maybe_raw(Bin, true) -> Bin;
maybe_raw(Bin, _) -> hex_digest(Bin).

hex_digest(Bin) ->
    iolist_to_binary([io_lib:format("~2.16.0b", [B]) || <<B>> <= Bin]).

const_eq(<<A, R1/binary>>, <<B, R2/binary>>, Acc) ->
    const_eq(R1, R2, Acc bor (A bxor B));
const_eq(<<>>, <<>>, Acc) ->
    Acc;
const_eq(_, _, _) ->
    1.

rand_range(Min, Max) when Min =:= Max -> Min;
rand_range(Min, Max) when Min < Max -> rand_between(Min, Max);
rand_range(Min, Max) -> rand_between(Max, Min).

rand_between(Lo, Hi) ->
    Lo + rand:uniform(Hi - Lo + 1) - 1.

map_algo(Algo) ->
    case string:lowercase(Algo) of
        <<"md5">> -> {ok, md5};
        <<"sha1">> -> {ok, sha};
        <<"sha224">> -> {ok, sha224};
        <<"sha256">> -> {ok, sha256};
        <<"sha384">> -> {ok, sha384};
        <<"sha512">> -> {ok, sha512};
        <<"sha3-256">> -> {ok, sha3_256};
        <<"sha3-512">> -> {ok, sha3_512};
        _ -> error
    end.

algo_list() ->
    Algos = [
        <<"md5">>,
        <<"sha1">>,
        <<"sha224">>,
        <<"sha256">>,
        <<"sha384">>,
        <<"sha512">>,
        <<"sha3-256">>,
        <<"sha3-512">>
    ],
    lists:foldl(fun(A, Acc) -> pinchpi_array:append(Acc, A) end, pinchpi_array:new(), Algos).
