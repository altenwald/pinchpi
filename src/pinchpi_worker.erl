-module(pinchpi_worker).

-behaviour(gen_server).

-export([start_link/2, await/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-record(state, {
    code :: binary(),
    opts :: map(),
    status = running :: running | {done, term()},
    waiters = [] :: [gen_server:from()]
}).

-type state() :: #state{}.

-spec start_link(binary(), map()) -> {ok, pid()} | {error, term()}.
start_link(Code, Opts) when is_binary(Code) andalso is_map(Opts) ->
    gen_server:start_link(?MODULE, [Code, Opts], []).

-spec await(pid(), timeout()) -> term().
await(Pid, Timeout) when is_pid(Pid) ->
    gen_server:call(Pid, await, Timeout).

-spec init([binary() | map()]) -> {ok, state()}.
init([Code, Opts]) when is_binary(Code) andalso is_map(Opts) ->
    self() ! run,
    {ok, #state{code = Code, opts = Opts}}.

-spec handle_call(term(), gen_server:from(), state()) ->
    {reply, term(), state()} | {noreply, state()}.
handle_call(await, _From, #state{status = {done, Result}} = State) ->
    {reply, Result, State};
handle_call(await, From, #state{status = running, waiters = Waiters} = State) ->
    {noreply, State#state{waiters = [From | Waiters]}};
handle_call(_Req, _From, State) ->
    {reply, {error, unknown_call}, State}.

-spec handle_cast(term(), state()) -> {noreply, state()}.
handle_cast(_Msg, State) ->
    {noreply, State}.

-spec handle_info(term(), state()) -> {noreply, state()}.
handle_info(run, #state{code = Code, opts = Opts, waiters = Waiters} = State) ->
    Result =
        try
            pinchpi_eval:run(Code, Opts)
        catch
            Class:Reason ->
                {error, {Class, Reason}}
        end,
    lists:foreach(fun(From) -> gen_server:reply(From, Result) end, lists:reverse(Waiters)),
    {noreply, State#state{status = {done, Result}, waiters = []}};
handle_info(_Info, State) ->
    {noreply, State}.

-spec terminate(term(), state()) -> ok.
terminate(_Reason, _State) ->
    ok.
