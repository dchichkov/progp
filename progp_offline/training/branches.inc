// Each child owns its VM, journal, SQLite store, output files and fixed share
// of the total allowance. No branch receives a sibling's subsequent evidence.
static int64_t millis() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count();
}
void open_run(const fs::path& dir) {
    require(fs::create_directories(dir),"Use a fresh run directory");
    fs::current_path(dir);
    log.exceptions(std::ios::failbit|std::ios::badbit);
    log.open("trace.jsonl");
    write_data("inputs.json",inputs.dump());
    if(inputs.at("task")=="study") write_data("physical.json",physical.dump());
    setenv("LOONA_EXCHANGE_DIR",(fs::current_path()/"exchanges").c_str(),1);
}
J branches(const J& args) {
    int count=args.at(0);
    require(count==inputs.at("count") && count>=2 && count<=4,"Invalid branch count");
    if(replay) return next.at("outcome");
    vector<pid_t> workers;
    for(int slot=1;slot<=count;++slot) {
        auto pid=fork();
        if(!pid) {
            int status=2;
            try {
                Port child;
                child.inputs=inputs.at("work");
                child.inputs["search"]={{"id",inputs.at("search_id")},{"slot",slot},{"count",count},
                    {"parent",args.at(1)},{"source_sha256",inputs.at("source_sha256")}};
                if(inputs.contains("fixtures")) child.inputs["fixture"]=inputs.at("fixtures").at(slot-1);
                child.physical=physical;
                child.controller.world=controller.world;
                child.live=child.inputs.at("live");
                child.cents=child.inputs.at("budget_cents");
                child.open_run("branch-"+std::to_string(slot));
                if(!freopen("result.log","w",stdout) || !freopen("errors.log","w",stderr)) _exit(2);
                status=child.run()?0:1;
            } catch(const std::exception& e) { std::cerr<<e.what()<<std::endl; }
            _exit(status);
        }
        workers.push_back(pid);
    }
    J joined=J::array();
    for(int i=0;i<count;++i) {
        int status=0;
        auto pid=workers.at(i);
        if(pid>0) while(waitpid(pid,&status,0)<0) require(errno==EINTR,"Wait failed");
        int code=pid<0?127:WIFEXITED(status)?WEXITSTATUS(status):128+WTERMSIG(status);
        auto path=fs::path("branch-"+std::to_string(i+1));
        J row={{"slot",i+1},{"exit",code},{"head",nullptr},{"passed",false},{"status","incomplete"}};
        if((code==0 || code==1) && fs::exists(path/"summary.json")) {
            Audit audit(path);
            auto& result=audit.summary.at("result");
            bool target=inputs.at("work").at("task")=="controller";
            bool passed=result.at(target?"offline_passed":"verified");
            require(passed==(code==0),"Inconsistent worker result");
            row["head"]=audit.summary.at("head");
            row["started_ms"]=audit.rows.front().at("at_ms");
            row["finished_ms"]=audit.rows.back().at("at_ms");
            row["calls"]=audit.turns.size();
            row["events"]=audit.rows.size();
            row["passed"]=passed;
            row["status"]=passed?"passed":"failed";
            row["revision"]=target?result.at("candidate").at("revision"):result.at("revision");
            if(passed) {
                string artifact=target?result.at("candidate").at("path"):result.at("skill");
                row["bytes"]=fs::file_size(path/artifact);
            }
        }
        joined.push_back(row);
    }
    return joined;
}
