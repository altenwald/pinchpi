-module(pinchpi_eval_sup).

-behaviour(supervisor).

-export([start_link/0, start_child/2, stop_child/1, init/1]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec start_child(binary() | tuple(), map()) -> {ok, pid()} | {error, term()}.
start_child(Code, Opts) when (is_binary(Code) orelse is_tuple(Code)) andalso is_map(Opts) ->
    supervisor:start_child(?MODULE, [Code, Opts]).

-spec stop_child(pid()) -> ok | {error, term()}.
stop_child(Pid) when is_pid(Pid) ->
    supervisor:terminate_child(?MODULE, Pid).

-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init([]) ->
    SupFlags = #{
        strategy => simple_one_for_one,
        intensity => 0,
        period => 1
    },
    WorkerSpec = #{
        id => pinchpi_worker,
        start => {pinchpi_worker, start_link, []},
        restart => temporary,
        shutdown => brutal_kill,
        type => worker,
        modules => [pinchpi_worker]
    },
    {ok, {SupFlags, [WorkerSpec]}}.
