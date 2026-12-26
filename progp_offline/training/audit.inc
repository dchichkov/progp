// Cross-check the three persisted representations. Never evaluate a recorded
// program, prompt or command to inspect a run.
J json_lines(const fs::path& path) {
    std::istringstream in(read(path,32*1024*1024));
    string line;
    J rows=J::array();
    while(std::getline(in,line)) rows.push_back(J::parse(line));
    return rows;
}
fs::path journal_path(const fs::path& dir) {
    fs::path file;
    if(fs::is_directory(dir/"exchanges"))
        for(const auto& item:fs::directory_iterator(dir/"exchanges")) {
            if(item.path().extension()!=".jsonl") continue;
            require(file.empty(),"Multiple exchange sessions in a single run");
            file=item.path();
        }
    return file;
}
void logged_request(const J& payload,const J& context) {
    auto path=journal_path(".");
    require(!path.empty(),"Exchange journal unavailable, refusing API call");
    auto rows=json_lines(path);
    auto& row=rows.back();
    require(row.at("event")=="request" && row.at("data").at("payload")==payload &&
            row.at("data").at("context")==context,"Request was not journaled");
}
struct Audit {
    J rows,config,summary,turns=J::array();
    string journal_hash;
    Audit(const fs::path& dir,const J& expected=nullptr,bool child=false) {
        rows=json_lines(dir/"trace.jsonl");
        config=J::parse(read(dir/"inputs.json",262144));
        summary=expected.is_null()?J::parse(read(dir/"summary.json",262144)):expected;
        require(rows.size()==summary.at("events") && rows.at(0).at("event")=="start" &&
                rows.at(0).at("outcome")==config,"Missing events or changed inputs");
        require(!child || config.at("task")!="search","Nested search");
        auto db=dir/"episodes.sqlite3";
        require(fs::is_regular_file(db),"Missing episode store");
        Runtime mailbox;
        mailbox.open_store(db.string(),"reviewer@progp.test");
        mailbox.define(read(here/"training/episode.arti"));
        string head;
        J requests=J::array();
        int id=0,answers=0;
        for(const auto& row:rows) {
            auto mail=pure(mailbox,"(episode "+std::to_string(id)+")");
            auto n=std::to_string(++id);
            auto parent=row.at("parent");
            require(row.at("id")==id && row.at("previous")==head &&
                    (parent.is_null() || (parent.is_number_integer() && parent>0 && parent<id)),
                    "Broken trace chain at "+n);
            head=sha256(row.dump());
            J body=row;
            for(auto key:{"id","at_ms","previous"}) body.erase(key);
            string topic=row.at("stream").get<string>()+"/["+n+"]";
            if(!row.contains("at_ms") && rows.size()<10 && mail.at(3)=="development/"+n)
                topic="development/"+n; // unambiguous, early single-digit mailbox format
            require(mail==J::array({id,parent,"reviewer@progp.test",topic,body}),"Episode mismatch at "+n);
            if(row.at("effect")=="responses") requests.push_back(id);
            if(row.at("event")=="response") ++answers;
        }
        require(pure(mailbox,"(episode "+std::to_string(id)+")").is_null() &&
                head==summary.at("head") && answers==int(requests.size()),"Incomplete trace");
        auto path=journal_path(dir);
        J log=J::array();
        if(!path.empty()) {
            log=json_lines(path);
            journal_hash=sha256(read(path,32*1024*1024));
        }
        bool live=config.value("live",false);
        require(log.size()==(live?3*requests.size():0),"Missing or extra exchange records");
        for(size_t i=0;i<requests.size();++i) {
            int request=requests[i];
            const auto& q=rows.at(request-1);
            const auto& r=rows.at(request);
            const auto& reply=r.at("outcome");
            require(r.at("event")=="response" && r.at("parent")==request &&
                    r.at("observation")==q.at("event"),"Disconnected response");
            if(!live) {
                require(reply.at("fixture")==true,"Unjournaled response");
                continue;
            }
            string session=path.stem().string();
            size_t index=3*i;
            for(auto event:{"request","response","decision"}) {
                const auto& row=log.at(index++);
                require(row.at("schema")==1 && row.at("mode")=="development" &&
                        row.at("event")==event && row.at("turn")==i+1 &&
                        row.at("session")==session,"Invalid exchange order or session");
            }
            const auto& req=log.at(index-3).at("data");
            const auto& answer=log.at(index-2).at("data");
            const auto& receipt=log.at(index-1).at("data");
            const auto& payload=req.at("payload");
            const auto& context=req.at("context");
            if(config.contains("search"))
                require(context.at("search")==config.at("search"),"Missing exchange branch metadata");
            string model=q.at("event")=="edit"?"gpt-6.1-terra":"gpt-6.1-sol";
            string tier=q.at("event")=="edit"?"default":"flex";
            string served=answer.at("model");
            require(context.at("event_id")==request && context.at("role")==q.at("event") &&
                    payload==q.at("outcome") && payload.at("model")==model &&
                    payload.at("service_tier")==tier && r.at("effect")==model &&
                    (served==model || served.find(model+"-")==0) &&
                    answer.at("service_tier")==tier && answer.at("status")=="completed" &&
                    answer.at("id")==reply.at("id") && answer.at("usage")==reply.at("usage") &&
                    reply.at("model")==served && reply.at("tier")==tier &&
                    receipt.at("status")=="received" && receipt.at("detail").at("event_id")==request,
                    "Exchange metadata mismatch");
            const auto& output=answer.at("output");
            require(output.size()==1 && output[0].at("role")=="assistant" &&
                    output[0].at("content")==J::array({{{"type","output_text"},{"text",reply.at("text")}}}),
                    "Visible response mismatch");
            turns.push_back({{"session",session},{"turn",i+1},{"request",request},
                {"response",request+1},{"started_ms",log[index-3].at("at_ms")},
                {"finished_ms",log[index-2].at("at_ms")}});
        }
        if(fs::exists(dir/"integrity.json"))
            require(J::parse(read(dir/"integrity.json"))==report(),"Integrity receipt mismatch");
        if(config.at("task")=="search") check_branches(dir);
    }
    void check_branches(const fs::path& dir) const {
        auto& join=rows.at(2);
        auto& joined=join.at("outcome");
        auto& selection=rows.back();
        require(join.at("event")=="join" && selection.at("event")=="selection" &&
                joined.size()==config.at("count") && rows.size()==joined.size()+4 &&
                selection.at("outcome")==summary.at("result"),"Missing search result");
        int index=0;
        for(const auto& branch:joined) {
            ++index;
            require(branch.at("slot")==index && rows.at(index+2).at("outcome")==branch,
                    "Missing branch record");
            if(branch.at("status")=="incomplete") {
                require(branch.at("head").is_null() && branch.at("passed")==false,
                        "Incomplete branch cannot pass");
                continue;
            }
            Audit worker(dir/("branch-"+std::to_string(index)),nullptr,true);
            J link={{"id",config.at("search_id")},{"parent",join.at("observation")},{"slot",index},
                    {"count",config.at("count")},{"source_sha256",config.at("source_sha256")}};
            J work=config.at("work");
            work["search"]=link;
            if(config.contains("fixtures")) work["fixture"]=config.at("fixtures").at(index-1);
            require(work==worker.config && sha256(work.at("source"))==link.at("source_sha256") &&
                    worker.summary.at("head")==branch.at("head") && worker.turns.size()==branch.at("calls") &&
                    worker.summary.at("result").at(work.at("task")=="controller"?"offline_passed":"verified")
                        ==branch.at("passed"),"Mismatched branch trace");
        }
    }
    J report() const {
        return J{{"head",summary.at("head")},{"events",rows.size()},{"episodes",rows.size()},
                 {"live_turns",turns.size()},{"journal_sha256",journal_hash}};
    }
};
