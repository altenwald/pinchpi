-module(pinchpi_sup).

-behaviour(supervisor).

-export([start_link/0, init/1]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init([]) ->
    _ = pinchpi:default_cache(),
    SupFlags = #{
        strategy => one_for_one,
        intensity => 5,
        period => 10
    },
    EvalSup = #{
        id => pinchpi_eval_sup,
        start => {pinchpi_eval_sup, start_link, []},
        restart => permanent,
        shutdown => infinity,
        type => supervisor,
        modules => [pinchpi_eval_sup]
    },
    {ok, {SupFlags, [EvalSup]}}.
