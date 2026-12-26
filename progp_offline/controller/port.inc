// Capability boundary for the controller profile. The Arti program chooses the
// stages, test vectors, expected values, repair trigger and acceptance criteria.
struct Controller {
    fs::path dir;
    string lang, world;
    J profile(const string& source) {
        Runtime isolated;
        isolated.define(source);
        auto p=pure(isolated,"(profile)",8192);
        require(p.at("goal").is_string() && p.at("x3").is_boolean(),"Invalid profile");
        std::set<int> seen;
        for(string key:{"native","sil"}) {
            const auto& cases=p.at(key);
            require(cases.is_array() && cases.size()==2 && cases[0].is_array() &&
                cases[1].is_array() && !cases[0].empty() && cases[0].size()==cases[1].size()
                && cases[0].size()<=64,"Expected [inputs outputs] for "+key);
            for(const auto& column:cases) for(const auto& v:column)
                require(v.is_number_integer() && v>=-100000 && v<=100000,"Invalid test integer");
            for(const auto& v:cases[0])
                require(seen.insert(v.get<int>()).second,"Duplicate or overlapping test input");
        }
        const auto& threshold=p.at("newton-mm");
        if(!threshold.is_null()) {
            auto speed=p["native"][1].back().get<int>();
            require(threshold.is_number_integer() && threshold>0 && speed>=0 && speed<=400,
                    "Invalid Newton threshold or speed");
        }
        return p;
    }
    J prepare(const J& a,bool replay,int seq) {
        string source=a.at(0);
        require(!source.empty() && source.size()<16384,"Invalid controller source");
        dir="revision-"+std::to_string(seq);
        auto path=dir/("controller."+lang);
        if(replay) require(read(path)==source,"Controller source changed");
        else {
            require(fs::create_directory(dir),"Existing revision");
            write_data(path,source);
        }
        return J{{"path",path.string()},{"revision",sha256(lang+"\n"+source)}};
    }
    int execute(const string& op,const string& target,const string& param,const string& in,const J& config) {
        if(op=="simulate") {
            require(sha256(world)==config.at("world"),"Simulation input changed");
            write_data(dir/"world.usd",world);
        }
        write_data(dir/"stdin",in);
        require(sha256(read(here/"controller/tool"))==config.at("tool"),"Tool definition changed");
        pid_t child=fork();
        require(child>=0,"fork failed");
        if(!child) {
            auto tool=here/"controller/tool";
            auto root="LOONA_ROOT="+loona.string();
            auto host="LOONA_HOST_BUILD="+string(getenv("LOONA_HOST_BUILD"));
            if(chdir(dir.c_str()) || !freopen("stdin","r",stdin) ||
               !freopen("stdout","w",stdout) || !freopen("stderr","w",stderr)) _exit(126);
            struct rlimit bound={4194304,4194304};
            if(setrlimit(RLIMIT_FSIZE,&bound)) _exit(126);
            execl("/usr/bin/env","env","-i","PATH=/usr/bin:/bin","HOME=/tmp",
                  root.c_str(),host.c_str(),tool.c_str(),op.c_str(),target.c_str(),param.c_str(),nullptr);
            _exit(127);
        }
        int status;
        while(waitpid(child,&status,0)<0) require(errno==EINTR,"waitpid failed");
        return WIFEXITED(status)?WEXITSTATUS(status):128+WTERMSIG(status);
    }
    J tool(const J& a,const J& config,bool replay,const J& next,int next_id) {
        string op=a.at(0),target=a.at(1),param=lang;
        const J& data=a.at(2);
        require(!dir.empty() && ((op=="simulate" && target=="newton") ||
            ((op=="build" || op=="run") && (target=="host" || (target=="x3" && lang=="cpp")))),
            "Invalid controller tool");
        string in;
        if(op=="run") {
            require(data.is_array() && data.size()<=64,"Invalid test input");
            for(const auto& x:data) in+=std::to_string(x.get<int>())+"\n";
        }
        if(op=="simulate") {
            int speed=data.get<int>();
            require(0<=speed && speed<=400,"Invalid drive");
            param=std::to_string(speed);
        }
        auto artifact=dir/(op=="simulate"?"prediction.usd":lang=="py"?"controller.py":target);
        if(replay && op=="simulate")
            require(sha256(read(dir/"world.usd",4194304))==config.at("world"),"Simulation input changed");
        int code=replay ? next.at("outcome").at("exit").get<int>() : execute(op,target,param,in,config);
        J result={{"exit",code},{"ok",code==0},{"infrastructure",false}};
        for(string file:{"stdout","stderr"}) {
            // Keep even rejected or non-text diagnostic streams in the run.
            auto path=dir/(std::to_string(next_id)+"."+file);
            if(!replay) fs::rename(dir/file,path);
            auto bytes=fs::file_size(path)?read(path,4194304):"";
            if(bytes.size()>8192 || bytes.find('\0')!=string::npos) {
                result[file]="Non-text or oversized output: "+sha256(bytes);
                result["ok"]=false;
            } else {
                auto text=J::parse(J(bytes).dump(-1,' ',false,J::error_handler_t::replace));
                if(text!=bytes) result["ok"]=false;
                result[file]=text;
            }
        }
        if(result.at("stderr").get<string>().find("bwrap:")!=string::npos || code==126 || code==127)
            result["infrastructure"]=true;
        if(result["ok"]==true) try {
            if(op=="run") {
                auto values=J::array();
                std::istringstream out(result.at("stdout").get<string>());
                string token;
                while(out>>token) {
                    auto value=J::parse(token);
                    require(value.is_number_integer() && value>=-100000 && value<=100000 &&
                            values.size()<data.size(),"Invalid controller output");
                    values.push_back(value);
                }
                require(values.size()==data.size(),"Wrong number of outputs");
                result["values"]=values;
            } else {
                if(op=="simulate") {
                    auto report=J::parse(result.at("stdout").get<string>());
                    require(report.at("simulated")==true && report.at("event")=="newton_rollout" &&
                        report.at("drive")==J::array({{233,23,-23},{500,0,0},{4108,data,data},{1000,0,0}}),
                        "Unexpected simulation report");
                    result["travel_mm"]=std::lround(1000*report.at("ball_travel_m").get<double>());
                }
                result["sha256"]=sha256(read(artifact,4194304));
            }
        } catch(const std::exception& e) {
            result["ok"]=false;
            result["error"]=e.what();
        }
        if(replay && next.at("outcome").contains("sha256"))
            require(result.at("sha256")==next.at("outcome").at("sha256"),"Artifact changed");
        return result;
    }
};
