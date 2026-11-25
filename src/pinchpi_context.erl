-module(pinchpi_context).

-export([
    new/0,
    new/1,
    destroy/1,
    get_var/2,
    set_var/3,
    unset_var/2,
    isset_var/2,
    bind_ref/3,
    bind_global/2,
    push_frame/1,
    pop_frame/1,
    current_frame/1,
    register_func/3,
    get_func/2,
    register_class/3,
    get_class/2,
    set_current_class/2,
    get_current_class/1,
    set_current_ns/2,
    alloc_heap/2,
    read_heap/2,
    write_heap/3,
    define_const/3,
    get_const/2,
    write_output/2,
    get_output/1,
    set_output/2,
    get_env/1,
    resolve_include/3
]).

-export_type([ctx/0]).

-record(ctx, {
    heap :: pinchpi_mem:heap(),
    frames = [#{}] :: [#{binary() => term()}],
    functions = #{} :: #{binary() => pinchpi_struct:struct_map()},
    classes = #{} :: #{binary() => pinchpi_struct:struct_map()},
    current_class = undefined :: binary() | undefined,
    current_ns = <<>> :: binary(),
    constants = #{} :: #{binary() => term()},
    env = #{} :: #{binary() => binary()},
    fs_mod = pinchpi_fs_sandbox :: module(),
    fs_opts = #{} :: map(),
    included_files = #{} :: #{binary() => true},
    output = [] :: [binary()]
}).

-opaque ctx() :: #ctx{}.

-spec new() -> ctx().
new() ->
    new(#{}).

-spec new(map()) -> ctx().
new(Opts) when is_map(Opts) ->
    Env = maps:get(env, Opts, #{}),
    FsMod = maps:get(fs_mod, Opts, pinchpi_fs_sandbox),
    FsOpts = maps:merge(
        #{include_paths => maps:get(include_paths, Opts, [])},
        maps:get(fs_opts, Opts, #{})
    ),
    RootFrame = init_superglobals(Opts, Env),
    Ctx0 = #ctx{
        heap = pinchpi_mem:new(),
        frames = [RootFrame],
        env = Env,
        fs_mod = FsMod,
        fs_opts = FsOpts
    },
    register_builtins(Ctx0).

-spec destroy(ctx()) -> ok.
destroy(#ctx{heap = Heap}) ->
    pinchpi_mem:destroy(Heap).

-spec get_var(ctx(), binary()) -> term().
get_var(#ctx{heap = Heap, frames = [Frame | _] = Frames}, Name) ->
    case maps:find(Name, Frame) of
        {ok, Val} ->
            deref(Heap, Val);
        error ->
            case is_superglobal(Name) of
                true ->
                    Root = lists:last(Frames),
                    case maps:find(Name, Root) of
                        {ok, RootVal} -> deref(Heap, RootVal);
                        error -> undefined
                    end;
                false ->
                    undefined
            end
    end.

-spec set_var(ctx(), binary(), term()) -> ctx().
set_var(#ctx{heap = Heap, frames = [Frame | Rest]} = Ctx, Name, Value) ->
    case maps:find(Name, Frame) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref} ->
            ok = pinchpi_mem:write(Heap, Ref, Value),
            Ctx;
        _ ->
            Ctx#ctx{frames = [Frame#{Name => Value} | Rest]}
    end.

-spec unset_var(ctx(), binary()) -> ctx().
unset_var(#ctx{frames = [Frame | Rest]} = Ctx, Name) ->
    Ctx#ctx{frames = [maps:remove(Name, Frame) | Rest]}.

-spec isset_var(ctx(), binary()) -> boolean().
isset_var(Ctx, Name) ->
    get_var(Ctx, Name) =/= undefined.

-spec bind_ref(ctx(), binary(), binary()) -> ctx().
bind_ref(#ctx{heap = Heap, frames = [Frame | Rest]} = Ctx, TargetName, SourceName) ->
    {Ref, Frame1} = ensure_ref(Heap, Frame, SourceName),
    Ctx#ctx{frames = [Frame1#{TargetName => Ref} | Rest]}.

-spec bind_global(ctx(), binary()) -> ctx().
bind_global(#ctx{frames = [_Only]} = Ctx, _Name) ->
    Ctx;
bind_global(#ctx{heap = Heap, frames = [Top | Middle]} = Ctx, Name) ->
    GlobalFrame = lists:last(Middle),
    {Ref, NewGlobal} = ensure_ref(Heap, GlobalFrame, Name),
    NewMiddle = lists:droplast(Middle) ++ [NewGlobal],
    Ctx#ctx{frames = [Top#{Name => Ref} | NewMiddle]}.

-spec push_frame(ctx()) -> ctx().
push_frame(#ctx{frames = Frames} = Ctx) ->
    Ctx#ctx{frames = [#{} | Frames]}.

-spec pop_frame(ctx()) -> ctx().
pop_frame(#ctx{frames = [_Top | Rest]} = Ctx) when Rest =/= [] ->
    Ctx#ctx{frames = Rest}.

-spec current_frame(ctx()) -> #{binary() => term()}.
current_frame(#ctx{heap = Heap, frames = [Frame | _]}) ->
    maps:map(fun(_K, Val) -> deref(Heap, Val) end, Frame).

-spec register_func(ctx(), binary(), pinchpi_struct:struct_map()) -> ctx().
register_func(#ctx{functions = Funcs, current_ns = Ns} = Ctx, Name, FnDef) when is_binary(Name) ->
    Full = qualify_ns(Ns, Name),
    Ctx#ctx{functions = Funcs#{string:lowercase(Full) => FnDef}}.

-spec get_func(ctx(), binary()) -> {ok, pinchpi_struct:struct_map()} | error.
get_func(#ctx{functions = Funcs, current_ns = Ns}, Name) when is_binary(Name) ->
    lookup_namespaced(Name, Ns, Funcs).

-spec register_class(ctx(), binary(), pinchpi_struct:struct_map()) -> ctx().
register_class(#ctx{classes = Classes, current_ns = Ns} = Ctx, Name, Def) when is_binary(Name) ->
    Full = qualify_ns(Ns, Name),
    Def1 = Def#{name := Full},
    Ctx#ctx{classes = Classes#{string:lowercase(Full) => Def1}}.

-spec get_class(ctx(), binary()) -> {ok, pinchpi_struct:struct_map()} | error.
get_class(#ctx{classes = Classes, current_ns = Ns}, Name) when is_binary(Name) ->
    lookup_namespaced(Name, Ns, Classes).

-spec set_current_ns(ctx(), binary()) -> ctx().
set_current_ns(Ctx, Ns) when is_binary(Ns) ->
    Trimmed = string:trim(Ns, leading, [$\\]),
    Ctx#ctx{current_ns = Trimmed}.

-spec qualify_ns(binary(), binary()) -> binary().
qualify_ns(<<>>, Name) ->
    string:trim(Name, leading, [$\\]);
qualify_ns(_Ns, <<"\\", Rest/binary>>) ->
    Rest;
qualify_ns(Ns, Name) ->
    <<Ns/binary, "\\", Name/binary>>.

-spec lookup_namespaced(binary(), binary(), #{binary() => V}) -> {ok, V} | error.
lookup_namespaced(<<"\\", Rest/binary>>, _Ns, Map) ->
    maps:find(string:lowercase(Rest), Map);
lookup_namespaced(Name, <<>>, Map) ->
    maps:find(string:lowercase(Name), Map);
lookup_namespaced(Name, Ns, Map) ->
    Qualified = string:lowercase(<<Ns/binary, "\\", Name/binary>>),
    case maps:find(Qualified, Map) of
        {ok, _} = Hit -> Hit;
        error -> maps:find(string:lowercase(Name), Map)
    end.

-spec set_current_class(ctx(), binary() | undefined) -> ctx().
set_current_class(Ctx, ClassName) ->
    Ctx#ctx{current_class = ClassName}.

-spec get_current_class(ctx()) -> binary() | undefined.
get_current_class(#ctx{current_class = ClassName}) ->
    ClassName.

-spec alloc_heap(ctx(), term()) -> pinchpi_struct:struct_map().
alloc_heap(#ctx{heap = Heap}, Val) ->
    pinchpi_mem:alloc(Heap, Val).

-spec read_heap(ctx(), pinchpi_struct:struct_map()) -> {ok, term()} | error.
read_heap(#ctx{heap = Heap}, Ref) ->
    pinchpi_mem:read(Heap, Ref).

-spec write_heap(ctx(), pinchpi_struct:struct_map(), term()) -> ok.
write_heap(#ctx{heap = Heap}, Ref, Val) ->
    pinchpi_mem:write(Heap, Ref, Val).

-spec define_const(ctx(), binary(), term()) -> ctx().
define_const(#ctx{constants = Consts} = Ctx, Name, Value) ->
    Ctx#ctx{constants = Consts#{Name => Value}}.

-spec get_const(ctx(), binary()) -> {ok, term()} | error.
get_const(#ctx{constants = Consts}, Name) ->
    maps:find(Name, Consts).

-spec write_output(ctx(), binary()) -> ctx().
write_output(#ctx{output = Out} = Ctx, Bin) when is_binary(Bin) ->
    Ctx#ctx{output = [Bin | Out]}.

-spec get_output(ctx()) -> binary().
get_output(#ctx{output = Out}) ->
    iolist_to_binary(lists:reverse(Out)).

-spec set_output(ctx(), binary()) -> ctx().
set_output(Ctx, Bin) when is_binary(Bin) ->
    Ctx#ctx{output = [Bin]}.

-spec get_env(ctx()) -> #{binary() => binary()}.
get_env(#ctx{env = Env}) ->
    Env.

-spec resolve_include(ctx(), atom(), binary()) ->
    {ok, binary(), module(), map(), ctx()} | {already_included, ctx()} | error.
resolve_include(
    #ctx{fs_mod = FsMod, fs_opts = FsOpts, included_files = Included} = Ctx,
    Kind,
    <<"/", _/binary>> = RawPath
) ->
    NormPath = pinchpi_fs_sandbox:normalize_abs_path(RawPath),
    IsOnce = Kind =:= include_once orelse Kind =:= require_once,
    case IsOnce andalso maps:is_key(NormPath, Included) of
        true ->
            {already_included, Ctx};
        false ->
            case pinchpi_fs:is_regular(FsMod, NormPath, FsOpts) of
                true ->
                    {ok, NormPath, FsMod, FsOpts, Ctx#ctx{
                        included_files = Included#{NormPath => true}
                    }};
                false ->
                    error
            end
    end;
resolve_include(_Ctx, _Kind, _RelativePath) ->
    error.

%% Internal helpers

-spec deref(pinchpi_mem:heap(), term()) -> term().
deref(Heap, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref) ->
    case pinchpi_mem:read(Heap, Ref) of
        {ok, Val} -> Val;
        error -> undefined
    end;
deref(_Heap, Val) ->
    Val.

-spec ensure_ref(pinchpi_mem:heap(), #{binary() => term()}, binary()) ->
    {pinchpi_struct:struct_map(), #{binary() => term()}}.
ensure_ref(Heap, Frame, Name) ->
    case maps:find(Name, Frame) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref} ->
            {Ref, Frame};
        {ok, Val} ->
            Ref = pinchpi_mem:alloc(Heap, Val),
            {Ref, Frame#{Name => Ref}};
        error ->
            Ref = pinchpi_mem:alloc(Heap, undefined),
            {Ref, Frame#{Name => Ref}}
    end.

-spec register_builtins(ctx()) -> ctx().
register_builtins(Ctx) ->
    StdClass = pinchpi_struct:ast(class_def, #{name => <<"stdClass">>}),
    Throwable = pinchpi_struct:ast(interface_def, #{name => <<"Throwable">>}),
    {ok, RcMembers} = pinchpi_parser:parse(
        <<"<?php function __construct(public string|object $target = '') {}">>
    ),
    RcClass = pinchpi_struct:ast(class_def, #{
        name => <<"ReflectionClass">>, members => RcMembers
    }),
    {ok, FiberMembers} = pinchpi_parser:parse(
        <<"<?php function __construct(public mixed $callback = null) {}">>
    ),
    FiberClass = pinchpi_struct:ast(class_def, #{
        name => <<"Fiber">>, members => FiberMembers
    }),
    {ok, ExcMembers} = pinchpi_parser:parse(
        <<
            "<?php "
            "function __construct("
            "public string $message = '', public int $code = 0, public ?Throwable $previous = null"
            ") {} "
            "function getMessage(): string { return $this->message; } "
            "function getCode(): int { return $this->code; } "
            "function getFile(): string { return '/eval'; } "
            "function getLine(): int { return 1; } "
            "function getTrace(): array { return []; } "
            "function getTraceAsString(): string { return ''; } "
            "function getPrevious(): ?Throwable { return $this->previous; } "
            "function __toString(): string { return get_class($this) . ': ' . $this->message; }"
        >>
    ),
    ExcClass = pinchpi_struct:ast(class_def, #{name => <<"Exception">>, members => ExcMembers}),
    {ok, SpvMembers} = pinchpi_parser:parse(
        <<
            "<?php "
            "function __construct(private mixed $value) {} "
            "function getValue(): mixed { return $this->value; }"
        >>
    ),
    SpvClass = pinchpi_struct:ast(class_def, #{
        name => <<"SensitiveParameterValue">>, members => SpvMembers
    }),
    WeakMapClass = pinchpi_struct:ast(class_def, #{name => <<"WeakMap">>}),
    Ctx1 = register_class(Ctx, <<"stdClass">>, StdClass),
    Ctx1a = register_class(Ctx1, <<"ReflectionClass">>, RcClass),
    Ctx1b = register_class(Ctx1a, <<"Fiber">>, FiberClass),
    Ctx1c = register_class(Ctx1b, <<"SensitiveParameterValue">>, SpvClass),
    Ctx1d = register_class(Ctx1c, <<"WeakMap">>, WeakMapClass),
    Ctx2 = register_class(Ctx1d, <<"Throwable">>, Throwable),
    ExcDefs = [
        {<<"Exception">>, undefined, [<<"Throwable">>]},
        {<<"Error">>, undefined, [<<"Throwable">>]},
        {<<"TypeError">>, <<"Error">>, []},
        {<<"ArgumentCountError">>, <<"TypeError">>, []},
        {<<"ValueError">>, <<"Error">>, []},
        {<<"ArithmeticError">>, <<"Error">>, []},
        {<<"DivisionByZeroError">>, <<"Error">>, []},
        {<<"FiberError">>, <<"Error">>, []},
        {<<"LogicException">>, <<"Exception">>, []},
        {<<"RuntimeException">>, <<"Exception">>, []},
        {<<"InvalidArgumentException">>, <<"LogicException">>, []},
        {<<"OutOfBoundsException">>, <<"RuntimeException">>, []},
        {<<"RangeException">>, <<"RuntimeException">>, []},
        {<<"BadMethodCallException">>, <<"LogicException">>, []}
    ],
    Ctx3 = lists:foldl(
        fun({N, Ext, Impl}, Acc) ->
            register_class(Acc, N, ExcClass#{name := N, extends => Ext, implements => Impl})
        end,
        Ctx2,
        ExcDefs
    ),
    Consts = [
        {<<"PHP_INT_MAX">>, 9223372036854775807},
        {<<"PHP_INT_MIN">>, -9223372036854775808},
        {<<"PHP_INT_SIZE">>, 8},
        {<<"PHP_EOL">>, <<"\n">>},
        {<<"PHP_VERSION">>, <<"8.4.0">>},
        {<<"PHP_MAJOR_VERSION">>, 8},
        {<<"PHP_MINOR_VERSION">>, 4},
        {<<"DIRECTORY_SEPARATOR">>, <<"/">>},
        {<<"E_ALL">>, 32767},
        {<<"E_ERROR">>, 1},
        {<<"E_WARNING">>, 2},
        {<<"E_PARSE">>, 4},
        {<<"E_NOTICE">>, 8},
        {<<"E_CORE_ERROR">>, 16},
        {<<"E_CORE_WARNING">>, 32},
        {<<"E_COMPILE_ERROR">>, 64},
        {<<"E_COMPILE_WARNING">>, 128},
        {<<"E_USER_ERROR">>, 256},
        {<<"E_USER_WARNING">>, 512},
        {<<"E_USER_NOTICE">>, 1024},
        {<<"E_STRICT">>, 2048},
        {<<"E_RECOVERABLE_ERROR">>, 4096},
        {<<"E_DEPRECATED">>, 8192},
        {<<"E_USER_DEPRECATED">>, 16384},
        {<<"SORT_ASC">>, 4},
        {<<"SORT_DESC">>, 3},
        {<<"SORT_REGULAR">>, 0},
        {<<"SORT_NUMERIC">>, 1},
        {<<"SORT_STRING">>, 2},
        {<<"SORT_NATURAL">>, 6},
        {<<"SORT_FLAG_CASE">>, 8},
        {<<"CASE_LOWER">>, 0},
        {<<"CASE_UPPER">>, 1},
        {<<"COUNT_NORMAL">>, 0},
        {<<"COUNT_RECURSIVE">>, 1},
        {<<"ASSERT_ACTIVE">>, 1},
        {<<"ASSERT_CALLBACK">>, 2},
        {<<"ASSERT_BAIL">>, 3},
        {<<"ASSERT_WARNING">>, 4},
        {<<"ASSERT_EXCEPTION">>, 5},
        {<<"M_PI">>, 3.141592653589793},
        {<<"M_E">>, 2.718281828459045},
        {<<"PHP_SAPI">>, <<"cli">>},
        {<<"PHP_OS">>, <<"Linux">>},
        {<<"PHP_OS_FAMILY">>, <<"Linux">>},
        {<<"ZEND_THREAD_SAFE">>, false},
        {<<"ZEND_DEBUG_BUILD">>, false}
    ],
    lists:foldl(fun({K, V}, Acc) -> define_const(Acc, K, V) end, Ctx3, Consts).

-spec init_superglobals(map(), map()) -> #{binary() => pinchpi_array:php_array()}.
init_superglobals(Opts, Env) ->
    Get = to_php_array(maps:get(get, Opts, #{})),
    Post = to_php_array(maps:get(post, Opts, #{})),
    Cookie = to_php_array(maps:get(cookie, Opts, #{})),
    Files = to_php_array(maps:get(files, Opts, #{})),
    EnvArr = to_php_array(Env),
    DefaultServer = #{<<"PHP_SELF">> => <<"/eval">>, <<"REQUEST_METHOD">> => <<"GET">>},
    ServerMap = maps:merge(DefaultServer, to_erl_map(maps:get(server, Opts, #{}))),
    Server = to_php_array(ServerMap),
    Request =
        case maps:find(request, Opts) of
            {ok, R} -> to_php_array(R);
            error -> pinchpi_array:merge(pinchpi_array:merge(Get, Post), Cookie)
        end,
    #{
        <<"_GET">> => Get,
        <<"_POST">> => Post,
        <<"_COOKIE">> => Cookie,
        <<"_FILES">> => Files,
        <<"_ENV">> => EnvArr,
        <<"_SERVER">> => Server,
        <<"_REQUEST">> => Request
    }.

-spec to_php_array(pinchpi_array:php_array() | map()) -> pinchpi_array:php_array().
to_php_array(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    Arr;
to_php_array(Map) when is_map(Map) ->
    lists:foldl(
        fun({K, V}, Acc) ->
            Val =
                case is_map(V) andalso not is_struct_map(V) of
                    true -> to_php_array(V);
                    false -> V
                end,
            pinchpi_array:put(Acc, K, Val)
        end,
        pinchpi_array:new(),
        lists:sort(maps:to_list(Map))
    );
to_php_array(_) ->
    pinchpi_array:new().

-spec to_erl_map(pinchpi_array:php_array() | map()) -> map().
to_erl_map(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    maps:from_list(pinchpi_array:to_list(Arr));
to_erl_map(Map) when is_map(Map) ->
    Map;
to_erl_map(_) ->
    #{}.

-spec is_struct_map(term()) -> boolean().
is_struct_map(#{'__struct__' := _}) -> true;
is_struct_map(_) -> false.

-spec is_superglobal(binary()) -> boolean().
is_superglobal(Name) ->
    lists:member(Name, [
        <<"_GET">>,
        <<"_POST">>,
        <<"_COOKIE">>,
        <<"_FILES">>,
        <<"_SERVER">>,
        <<"_ENV">>,
        <<"_REQUEST">>
    ]).
