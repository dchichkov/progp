// Native file adapter for label-turn. Only model-visible strings cross the
// student boundary. Checks, search metadata and outcomes stay on the side.
struct Training {
    Runtime grader;
    J flags=J::array(),runs=J::array(),searches=J::array();
    std::map<string,J> samples;
    std::set<string> heads;
    string policy=read(here/"training/label-turn.arti");
    Training() { grader.define(policy); }

    static J message(const char* role,const J& content) {
        require(content.is_string() && !content.get_ref<const string&>().empty(),"Expected text");
        const auto& text=content.get_ref<const string&>();
        for(auto marker:{"sk-proj-","sk-svcacct-","Authorization: Bearer ","OPENAI_API_KEY=",
                         "PRIVATE KEY-----","data:image/"})
            require(text.find(marker)==string::npos,"Sensitive sample needs local review");
        return J{{"role",role},{"content",content}};
    }
    static string family(const J& config) {
        auto task=config.at("task");
        // Keep fixes and reruns together even when the next prompt changes.
        if(task=="develop" && config.contains("suite"))
            return sha256(J::array({task,config.at("suite"),config.at("holdout")}).dump());
        if(task=="controller") return sha256(J::array({task,config.contains("world")?
            config.at("world"):config.at("profile")}).dump());
        return sha256(task.dump());
    }
    void example(const Audit& a,J info,const J& search) {
        int q=info.at("request"),r=info.at("response");
        auto& request=a.rows.at(q-1);
        auto& reply=a.rows.at(r-1).at("outcome");
        auto& payload=request.at("outcome");
        string role=request.at("event"),task=a.config.at("task");
        J checks=J::array(),evidence=J::array();
        bool unavailable=false;
        if(role!="review") {
            const auto& direct=a.rows.at(r);
            require(direct.at("parent")==r && direct.at("observation")==reply.at("text") &&
                    direct.at("event")==(task=="develop"?"test":"candidate"),
                    "Answer does not match evaluated source");
            info["source_sha256"]=sha256(reply.at("text"));
            if(task=="controller") info["revision"]=direct.at("outcome").at("revision");
            if(task=="study") info["revision"]=direct.at("outcome").at(0);
            if(task=="develop" && direct.at("outcome").is_object() && direct.at("outcome").at("compiled")==true)
                info["revision"]=direct.at("effect");
            for(size_t k=r;k<a.rows.size();++k) {
                const auto& event=a.rows[k];
                if(event.at("effect")=="responses") break;
                string kind=event.at("event");
                static const std::set<string> keep={"candidate","test","verify","proposal","judge",
                                                   "finish","consolidate","defer"};
                bool gate=keep.count(kind);
                if(gate) checks.push_back(event);
                if(gate || kind=="build" || kind=="run" || kind=="simulate") {
                    J stage={{"id",event.at("id")},{"stage",kind}};
                    const auto& result=event.at("outcome");
                    if(event.at("effect").is_string()) stage["target"]=event.at("effect");
                    if(result.is_object()) {
                        if(result.value("infrastructure",false)) unavailable=true;
                        for(auto key:{"ok","exit","travel_mm","compiled","hil","sil","offline_passed"})
                            if(result.contains(key)) stage[key]=result.at(key);
                        if(result.contains("failures")) stage["failures"]=result["failures"].size();
                    }
                    if(kind=="verify" && task=="study") stage["held"]=event.at("effect").size();
                    evidence.push_back(stage);
                }
            }
        }
        if(unavailable) checks=J::array();
        grader.world(literal(J{{"task",task},{"role",role},{"checks",checks}}));
        auto grade=pure(grader,"(label-turn (get now \"task\") (get now \"role\") (get now \"checks\"))");
        string label=grade.at(0);
        J prompt=J::array({message("system",payload.at("instructions")),message("user",payload.at("input"))});
        J completion=J::array({message("assistant",reply.at("text"))});
        string group=family(a.config);
        string prompt_id=sha256(prompt.dump());
        auto contract=J::array({group,role,a.config.value("language","arti"),a.rows.at(0).at("observation"),
            a.config.value("tool",""),a.config.contains("profile")?a.config.at("profile"):J(nullptr)});
        string match=sha256(prompt_id+sha256(contract.dump()));
        string sample=sha256(match+completion.dump());
        info.update(J{{"sample_id",sample},{"group_id",group},{"prompt_id",prompt_id},{"match_id",match},
            {"head",a.summary.at("head")},{"task",task},{"role",role},{"model",reply.at("model")},
            {"tier",reply.at("tier")},{"usage",reply.at("usage")},{"effort",payload.at("reasoning").at("effort")},
            {"label",label},{"reason",grade.at(1)},{"evidence",evidence},{"search",search}});
        if(a.config.contains("origin")) info["origin"]=a.config.at("origin");
        if(label=="good" || label=="bad") {
            J row={{"sample_id",sample},{"group_id",group},{"prompt_id",prompt_id},{"match_id",match},{"prompt",prompt},
                   {"completion",completion},{"reward",label=="good"?1:0},{"label",label=="good"}};
            auto entry=samples.emplace(sample,row);
            require(entry.first->second==row,"Conflicting grades for identical sample");
        }
        flags.push_back(info);
    }
    void collect(const fs::path& dir,const J& search=nullptr) {
        Audit a(dir);
        require(heads.insert(a.summary.at("head").get<string>()).second,"Run was selected twice");
        auto meta=a.report();
        meta["run"]=dir.filename().string();
        meta["task"]=a.config.at("task");
        runs.push_back(meta);
        if(a.config.at("task")=="search") {
            require(search.is_null(),"Nested search");
            const auto& joined=a.rows.at(2);
            const auto& selection=a.rows.back();
            auto winner=selection.at("outcome").at("winner");
            J race={{"id",a.config.at("search_id")},{"head",a.summary.at("head")},
                    {"parent",joined.at("observation")},{"source_sha256",a.config.at("source_sha256")},
                    {"count",a.config.at("count")},{"budget_cents",a.config.at("budget_cents")},
                    {"rule",selection.at("effect")},{"winner",winner},
                    {"ranked",selection.at("outcome").at("ranked")},{"branches",joined.at("outcome")}};
            searches.push_back(race);
            int index=0;
            for(const auto& slot:joined.at("outcome")) {
                ++index;
                if(slot.at("status")=="incomplete") continue;
                auto branch=slot;
                branch.update(J{{"id",race.at("id")},{"parent",race.at("parent")},
                    {"count",race.at("count")},{"selected",winner==index},
                    {"source_sha256",race.at("source_sha256")}});
                collect(dir/("branch-"+std::to_string(index)),branch);
            }
            return;
        }
        if(!search.is_null()) {
            const auto& link=a.config.at("search");
            for(auto key:{"id","slot","parent","count","source_sha256"})
                require(link.at(key)==search.at(key),"Mismatched branch identity");
            require(a.summary.at("head")==search.at("head") && a.turns.size()==search.at("calls") &&
                    sha256(a.config.at("source"))==link.at("source_sha256"),"Mismatched branch trace");
        } else require(!a.config.contains("search"),"Select the search root to include its siblings");
        for(auto turn:a.turns) {
            turn["run"]=meta.at("run");
            example(a,turn,search);
        }
    }
    void save(const fs::path& out) {
        J sft=J::array(),rl=J::array(),pairs=J::array(),counts={{"good",0},{"bad",0},{"review",0}};
        std::map<string,J> lines;
        std::map<string,vector<string>> rejected;
        for(const auto& item:samples) {
            const auto& row=item.second;
            rl.push_back(row);
            auto& line=lines[item.first];
            line["rl_line"]=rl.size();
            if(row.at("label")==true) {
                J messages=row.at("prompt");
                messages.push_back(row.at("completion")[0]);
                sft.push_back({{"messages",messages}});
                line["sft_line"]=sft.size();
            } else rejected[row.at("match_id")].push_back(item.first);
        }
        for(const auto& row:rl) if(row.at("label")==true)
            for(const auto& key:rejected[row.at("match_id")]) {
                const auto& bad=samples.at(key);
                require(row.at("prompt")==bad.at("prompt"),"Unmatched preference");
                pairs.push_back({{"prompt",row.at("prompt")},{"chosen",row.at("completion")},
                    {"rejected",bad.at("completion")},{"group_id",row.at("group_id")},
                    {"chosen_id",row.at("sample_id")},{"rejected_id",key}});
            }
        for(auto& flag:flags) {
            string label=flag.at("label");
            counts[label]=counts.at(label).get<int>()+1;
            if(label!="review") flag.update(lines.at(flag.at("sample_id")));
        }
        require(fs::create_directories(out),"Use a fresh export directory");
        J files=J::object();
        auto save_rows=[&](string name,const J& rows) {
            string text;
            for(const auto& record:rows) text+=record.dump()+"\n";
            write_data(out/name,text);
            files[name]={{"rows",rows.size()},{"sha256",sha256(text)}};
        };
        save_rows("sft.jsonl",sft);
        save_rows("rl.jsonl",rl);
        save_rows("preferences.jsonl",pairs);
        save_rows("flags.jsonl",flags);
        save_rows("searches.jsonl",searches);
        J manifest={{"schema","progp.offline.v1"},{"runs",runs},{"files",files},{"turn_labels",counts},
                    {"label_policy_sha256",sha256(policy)}};
        write_data(out/"label-turn.arti",policy);
        write_data(out/"README.md",read(here/"training/dataset.md"));
        write_data(out/"manifest.json",manifest.dump(2)+"\n");
        emit(J{{"turns",counts},{"sft",sft.size()},{"rl",rl.size()},{"pairs",pairs.size()},
               {"searches",searches.size()},{"runs",runs.size()}});
    }
};
