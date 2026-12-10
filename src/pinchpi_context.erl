-module(pinchpi_context).

-export([
    new/0,
    new/1,
    destroy/1,
    get_var/2,
    find_var/2,
    set_var/3,
    ensure_var_ref/2,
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
    io_op/2,
    resolve_include/3
]).

-export_type([ctx/0]).

-record(ctx, {
    heap :: pinchpi_mem:heap(),
    globals = #{} :: #{binary() => term()},
    frames = [] :: [#{binary() => term()}],
    functions = #{} :: #{binary() => pinchpi_struct:struct_map()},
    classes = #{} :: #{binary() => pinchpi_struct:struct_map()},
    current_class = undefined :: binary() | undefined,
    current_ns = <<>> :: binary(),
    constants = #{} :: #{binary() => term()},
    env = #{} :: #{binary() => binary()},
    fs_mod = pinchpi_fs_sandbox :: module(),
    fs_opts = #{} :: map(),
    io_mod = pinchpi_io_buffer :: module(),
    io_state = #{} :: term(),
    included_files = #{} :: #{binary() => true},
    code_cache = undefined :: ets:tid() | undefined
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
    IoMod = maps:get(io_mod, Opts, pinchpi_io_buffer),
    IoOpts = maps:merge(
        #{stdin => maps:get(stdin, Opts, <<>>)},
        maps:get(io_opts, Opts, #{})
    ),
    IoState = pinchpi_io:init(IoMod, IoOpts),
    CodeCache =
        case maps:get(code_cache, Opts, undefined) of
            undefined -> pinchpi:default_cache();
            false -> pinchpi:default_cache();
            C -> C
        end,
    RootFrame0 = pinchpi_array:init_superglobals(Opts, Env),
    RootFrame =
        case maps:get(globals, Opts, #{}) of
            ExtraGlobals when is_map(ExtraGlobals) -> maps:merge(RootFrame0, ExtraGlobals);
            _ -> RootFrame0
        end,
    Ctx0 = #ctx{
        heap = pinchpi_mem:new(),
        globals = RootFrame,
        frames = [],
        env = Env,
        fs_mod = FsMod,
        fs_opts = FsOpts,
        io_mod = IoMod,
        io_state = IoState,
        code_cache = CodeCache
    },
    pinchpi_lib:register_builtins(Ctx0).

-spec destroy(ctx()) -> ok.
destroy(#ctx{heap = Heap}) ->
    pinchpi_mem:destroy(Heap).

-spec get_var(ctx(), binary()) -> term().
get_var(Ctx, Name) ->
    case find_var(Ctx, Name) of
        {ok, Val} -> Val;
        error -> undefined
    end.

-spec find_var(ctx(), binary() | {global, binary()}) -> {ok, term()} | error.
find_var(#ctx{heap = Heap, globals = Globals}, {global, Name}) when is_binary(Name) ->
    case maps:find(Name, Globals) of
        {ok, Val} -> {ok, pinchpi_mem:deref(Heap, Val)};
        error -> error
    end;
find_var(#ctx{frames = [], globals = Globals} = Ctx, Name) when is_binary(Name) ->
    find_in_frame(Globals, Name, Ctx);
find_var(#ctx{frames = [Frame | _]} = Ctx, Name) when is_binary(Name) ->
    find_in_frame(Frame, Name, Ctx).

find_in_frame(Frame, Name, #ctx{heap = Heap, globals = Globals} = Ctx) ->
    case maps:find(Name, Frame) of
        {ok, Val} ->
            {ok, pinchpi_mem:deref(Heap, Val)};
        error when Name =:= <<"GLOBALS">> ->
            {ok,
                pinchpi_array:from_map(
                    maps:map(fun(_K, V) -> pinchpi_mem:deref(Heap, V) end, Globals)
                )};
        error when
            Name =:= <<"_GET">>;
            Name =:= <<"_POST">>;
            Name =:= <<"_COOKIE">>;
            Name =:= <<"_FILES">>;
            Name =:= <<"_SERVER">>;
            Name =:= <<"_ENV">>;
            Name =:= <<"_REQUEST">>
        ->
            find_var(Ctx, {global, Name});
        error ->
            error
    end.

-spec set_var(ctx(), binary() | {global, binary()}, term()) -> ctx().
set_var(#ctx{heap = Heap, globals = Globals} = Ctx, {global, Name}, Value) when is_binary(Name) ->
    Ctx#ctx{globals = set_in_frame(Heap, Globals, Name, Value)};
set_var(#ctx{heap = Heap, frames = [], globals = Globals} = Ctx, Name, Value) ->
    Ctx#ctx{globals = set_in_frame(Heap, Globals, Name, Value)};
set_var(#ctx{heap = Heap, frames = [Frame | Rest]} = Ctx, Name, Value) ->
    Ctx#ctx{frames = [set_in_frame(Heap, Frame, Name, Value) | Rest]}.

set_in_frame(_Heap, Frame, Name, {pinchpi_bind_ref, Ref}) ->
    Frame#{Name => Ref};
set_in_frame(Heap, Frame, Name, Value) ->
    case maps:find(Name, Frame) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref} ->
            ok = pinchpi_mem:write(Heap, Ref, Value),
            Frame;
        _ ->
            Frame#{Name => Value}
    end.

-spec ensure_var_ref(ctx(), binary()) -> {pinchpi_struct:struct_map(), ctx()}.
ensure_var_ref(#ctx{heap = Heap, frames = [], globals = Globals} = Ctx, Name) ->
    {Ref, Globals1} = pinchpi_mem:ensure_ref(Heap, Globals, Name),
    {Ref, Ctx#ctx{globals = Globals1}};
ensure_var_ref(#ctx{heap = Heap, frames = [Frame | Rest]} = Ctx, Name) ->
    {Ref, Frame1} = pinchpi_mem:ensure_ref(Heap, Frame, Name),
    {Ref, Ctx#ctx{frames = [Frame1 | Rest]}}.

-spec unset_var(ctx(), binary()) -> ctx().
unset_var(#ctx{frames = [], globals = Globals} = Ctx, Name) ->
    Ctx#ctx{globals = maps:remove(Name, Globals)};
unset_var(#ctx{frames = [Frame | Rest]} = Ctx, Name) ->
    Ctx#ctx{frames = [maps:remove(Name, Frame) | Rest]}.

-spec isset_var(ctx(), binary()) -> boolean().
isset_var(Ctx, Name) ->
    get_var(Ctx, Name) =/= undefined.

-spec bind_ref(ctx(), binary(), binary() | {closure_ref, term()}) -> ctx().
bind_ref(#ctx{frames = [], globals = Globals} = Ctx, TargetName, {closure_ref, Ref}) ->
    Ctx#ctx{globals = Globals#{TargetName => Ref}};
bind_ref(#ctx{frames = [Frame | Rest]} = Ctx, TargetName, {closure_ref, Ref}) ->
    Ctx#ctx{frames = [Frame#{TargetName => Ref} | Rest]};
bind_ref(#ctx{heap = Heap, frames = [], globals = Globals} = Ctx, TargetName, SourceName) when
    is_binary(SourceName)
->
    {Ref, Globals1} = pinchpi_mem:ensure_ref(Heap, Globals, SourceName),
    Ctx#ctx{globals = Globals1#{TargetName => Ref}};
bind_ref(#ctx{heap = Heap, frames = [Frame | Rest]} = Ctx, TargetName, SourceName) when
    is_binary(SourceName)
->
    {Ref, Frame1} = pinchpi_mem:ensure_ref(Heap, Frame, SourceName),
    Ctx#ctx{frames = [Frame1#{TargetName => Ref} | Rest]}.

-spec bind_global(ctx(), binary()) -> ctx().
bind_global(#ctx{frames = [], globals = Globals} = Ctx, Name) ->
    case maps:is_key(Name, Globals) of
        true -> Ctx;
        false -> Ctx#ctx{globals = Globals#{Name => undefined}}
    end;
bind_global(#ctx{heap = Heap, frames = [Top | Rest], globals = Globals} = Ctx, Name) ->
    {Ref, NewGlobals} = pinchpi_mem:ensure_ref(Heap, Globals, Name),
    Ctx#ctx{frames = [Top#{Name => Ref} | Rest], globals = NewGlobals}.

-spec push_frame(ctx()) -> ctx().
push_frame(#ctx{frames = Frames} = Ctx) ->
    Ctx#ctx{frames = [#{} | Frames]}.

-spec pop_frame(ctx()) -> ctx().
pop_frame(#ctx{frames = [_Top | Rest]} = Ctx) ->
    Ctx#ctx{frames = Rest}.

-spec current_frame(ctx() | {raw, ctx()}) -> #{binary() => term()}.
current_frame({raw, #ctx{frames = [], globals = Globals}}) ->
    Globals;
current_frame({raw, #ctx{frames = [Frame | _]}}) ->
    Frame;
current_frame(#ctx{heap = Heap, frames = [], globals = Globals}) ->
    maps:map(fun(_K, Val) -> pinchpi_mem:deref(Heap, Val) end, Globals);
current_frame(#ctx{heap = Heap, frames = [Frame | _]}) ->
    maps:map(fun(_K, Val) -> pinchpi_mem:deref(Heap, Val) end, Frame).

-spec register_func(ctx(), binary(), pinchpi_struct:struct_map()) -> ctx().
register_func(#ctx{functions = Funcs, current_ns = Ns} = Ctx, Name, FnDef) when is_binary(Name) ->
    Full = pinchpi_lib:ns_op(qualify, Name, Ns, undefined),
    Lower = pinchpi_lib:ascii_lower(Full),
    case pinchpi_extension:is_overridden(pinchpi_lib:active_extensions(), Lower) of
        true -> Ctx;
        false -> Ctx#ctx{functions = Funcs#{Lower => FnDef}}
    end.

-spec get_func(ctx(), binary()) -> {ok, pinchpi_struct:struct_map()} | error.
get_func(#ctx{functions = Funcs, current_ns = Ns}, Name) when is_binary(Name) ->
    pinchpi_lib:ns_op(lookup, Name, Ns, Funcs).

-spec register_class(ctx(), binary(), pinchpi_struct:struct_map()) -> ctx().
register_class(#ctx{classes = Classes, current_ns = Ns} = Ctx, Name, Def) when is_binary(Name) ->
    Full = pinchpi_lib:ns_op(qualify, Name, Ns, undefined),
    Def1 = pinchpi_object:index_class_members(Def#{name := Full}),
    Ctx#ctx{classes = Classes#{pinchpi_lib:ascii_lower(Full) => Def1}}.

-spec get_class(ctx(), binary()) -> {ok, pinchpi_struct:struct_map()} | error.
get_class(#ctx{classes = Classes, current_ns = Ns}, Name) when is_binary(Name) ->
    pinchpi_lib:ns_op(lookup, Name, Ns, Classes);
get_class(_, _) ->
    error.

-spec set_current_ns(ctx(), binary()) -> ctx().
set_current_ns(Ctx, Ns) when is_binary(Ns) ->
    Trimmed = string:trim(Ns, leading, [$\\]),
    Ctx#ctx{current_ns = Trimmed}.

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
    case maps:find(Name, Consts) of
        {ok, _} = Hit ->
            Hit;
        error ->
            case Name of
                <<"\\", Bare/binary>> -> maps:find(Bare, Consts);
                <<"namespace\\", Bare/binary>> -> maps:find(Bare, Consts);
                _ -> error
            end
    end.

-spec write_output(ctx(), binary()) -> ctx().
write_output(#ctx{io_mod = IoMod, io_state = IoState} = Ctx, Bin) when is_binary(Bin) ->
    Ctx1 = Ctx#ctx{io_state = pinchpi_io:write_stdout(IoMod, Bin, IoState)},
    pinchpi_lib:maybe_chunk_flush(Ctx1).

-spec get_output(ctx()) -> binary().
get_output(#ctx{io_mod = IoMod, io_state = IoState}) ->
    pinchpi_io:get_stdout(IoMod, IoState).

-spec io_op(
    {set_stdout | write_stderr, binary()}
    | {read_stdin, term()}
    | get_stderr
    | get_env
    | get_current_ns
    | get_code_cache
    | get_fs
    | promote_heap
    | list_classes
    | list_funcs
    | runtime_roots
    | snapshot
    | {restore_snapshot, term(), map()},
    ctx()
) ->
    term().
io_op({set_stdout, Bin}, #ctx{io_mod = IoMod, io_state = IoState} = Ctx) when is_binary(Bin) ->
    Ctx#ctx{io_state = pinchpi_io:set_stdout(IoMod, Bin, IoState)};
io_op({write_stderr, Bin}, #ctx{io_mod = IoMod, io_state = IoState} = Ctx) when is_binary(Bin) ->
    Ctx#ctx{io_state = pinchpi_io:write_stderr(IoMod, Bin, IoState)};
io_op({read_stdin, Req}, #ctx{io_mod = IoMod, io_state = IoState} = Ctx) ->
    {ok, Res, NewState} = pinchpi_io:read_stdin(IoMod, Req, IoState),
    {Res, Ctx#ctx{io_state = NewState}};
io_op(get_stderr, #ctx{io_mod = IoMod, io_state = IoState}) ->
    pinchpi_io:get_stderr(IoMod, IoState);
io_op(get_env, #ctx{env = Env}) ->
    Env;
io_op(get_current_ns, #ctx{current_ns = Ns}) ->
    Ns;
io_op(get_code_cache, #ctx{code_cache = Cache}) ->
    Cache;
io_op(get_fs, #ctx{fs_mod = FsMod, fs_opts = FsOpts}) ->
    {FsMod, FsOpts};
io_op(promote_heap, #ctx{heap = Heap} = Ctx) ->
    Ctx#ctx{heap = pinchpi_mem:promote_to_ets(Heap)};
io_op(list_classes, #ctx{classes = Classes}) ->
    [
        maps:get(name, Def, K)
     || {K, #{'__struct__' := 'Elixir.PinchPi.AST.ClassDef'} = Def} <- maps:to_list(Classes)
    ];
io_op(list_funcs, #ctx{functions = Funcs}) ->
    [
        maps:get(name, Def, K)
     || {K, #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef'} = Def} <- maps:to_list(Funcs)
    ];
io_op(runtime_roots, #ctx{globals = Globals, frames = Frames}) ->
    {Globals, Frames};
io_op(snapshot, #ctx{heap = Heap} = Ctx) ->
    {pinchpi_mem:snapshot(Heap), Ctx#ctx{heap = undefined, io_state = undefined, frames = []}};
io_op(
    {restore_snapshot, HeapSnap, Opts},
    #ctx{io_mod = IoMod, globals = Globals, fs_opts = FsOpts, env = Env} = Ctx
) ->
    Heap = pinchpi_mem:restore(HeapSnap),
    IoState = pinchpi_io:init(IoMod, Opts),
    SuperKeys = [
        K
     || {OptKey, K} <- [
            {get, <<"_GET">>},
            {post, <<"_POST">>},
            {cookie, <<"_COOKIE">>},
            {files, <<"_FILES">>},
            {server, <<"_SERVER">>},
            {env, <<"_ENV">>}
        ],
        maps:is_key(OptKey, Opts)
    ],
    Globals0 =
        case SuperKeys of
            [] ->
                Globals;
            _ ->
                SG = pinchpi_array:init_superglobals(Opts, maps:get(env, Opts, Env)),
                maps:merge(Globals, maps:with([<<"_REQUEST">> | SuperKeys], SG))
        end,
    ExtraGlobals = maps:get(globals, Opts, #{}),
    Globals1 = maps:merge(Globals0, ExtraGlobals),
    FsOpts1 =
        case maps:find(include_paths, Opts) of
            {ok, IncludePaths} -> FsOpts#{include_paths => IncludePaths};
            error -> FsOpts
        end,
    Cache = maps:get(code_cache, Opts, Ctx#ctx.code_cache),
    Ctx#ctx{
        heap = Heap,
        io_state = IoState,
        globals = Globals1,
        fs_opts = FsOpts1,
        code_cache = Cache
    }.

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
                    Ctx1 =
                        case Kind of
                            stat -> Ctx;
                            _ -> Ctx#ctx{included_files = Included#{NormPath => true}}
                        end,
                    {ok, NormPath, FsMod, FsOpts, Ctx1};
                false ->
                    error
            end
    end;
resolve_include(Ctx, Kind, RelativePath) when is_binary(RelativePath) ->
    resolve_include(Ctx, Kind, <<"/", RelativePath/binary>>).
