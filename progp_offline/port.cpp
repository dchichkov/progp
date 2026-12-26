// Native grants for checked .arti programs. External targets use controller/tool.
#include "progp_literal.hpp"
#include <filesystem>
#include <chrono>
#include <set>
#include <sys/resource.h>
#include <sys/wait.h>
namespace fs = std::filesystem;
using namespace x3::io;
using progp::Runtime;
using progp::sha256;
#include "native_exchange.inc"

namespace {
fs::path here, loona;
string read(const fs::path& p, size_t limit=65536) { return readfile(p.string(),limit); }
void write_data(const string& name,const string& data) {
    std::ofstream out(name);
    out.exceptions(std::ios::failbit|std::ios::badbit);
    out<<data;
    out.close();
}
J pure(Runtime& vm,const string& expr,int fuel=65536) {
    auto receipt=vm.start(expr,fuel).observe();
    require(receipt.status=="done","Unexpected effect in pure evaluation");
    return J::parse(receipt.data);
}
J check(const string& source,const J& inputs,const string& suite) {
    Runtime spec;
    auto original=spec.define(inputs.at("source"));
    bool compiled=false;
    try {
        Runtime vm;
        auto rev=vm.define(source);
        require(rev.name==original.name && rev.parameters==original.parameters,"Unexpected signature");
        compiled=true;
        auto tests=vm.define(inputs.at(suite));
        auto failed=pure(vm,"("+tests.name+" "+rev.name+")",16384);
        require(failed.is_array(),"Suite must return a vector of failures");
        return J{{"compiled",true},{"failures",failed}};
    } catch(const std::exception& e) {
        return J{{"compiled",compiled},{"failures",J::array({e.what()})}};
    }
}

// The VM admits the untrusted source in an empty world. A second pure VM
// binds the same canonical body to the observing operators in probe.arti.
J score(const string& source,const J& scene) {
    J out={{"error",nullptr},{"primitives",J::array()}};
    try {
        Runtime plain;
        auto rev=plain.define_score(source);
        plain.define(read(loona/"lovely2/progp_skills/exploration/seek.arti"));
        plain.define(read(here/"choice.arti"));
        auto input=literal(scene);
        plain.world(input);
        auto ranked=pure(plain,"(seek scout now)",8192);
        out["ranked"]=ranked.at(1);
        plain.world(literal(J{{"ranking",ranked}}));
        out["effect"]=pure(plain,"(choice (get now \"ranking\"))");
        require(!out["effect"].is_null(),"Invalid scout ranking");
        Runtime probe;
        probe.effect("record!");
        probe.attempt_log();
        probe.define(read(here/"probe.arti"));
        const string header="(defprog scout [scene view] ";
        require(rev.source.rfind(header,0)==0,"Unexpected score signature");
        string body=rev.source.substr(header.size(),rev.source.size()-header.size()-1);
        probe.define("(defprog measured [scene view] (probe scene view "
                     "(fn [get + - * / = < <= min max contains? len] "+body+")))");
        probe.define(read(here/"score.arti"));
        probe.world(input);
        auto traced=pure(probe,"(score now)");
        out["primitives"]=traced.at(1);
        require(traced.at(0).size()==ranked.at(1).size(),"Unexpected view count");
        for(size_t i=0;i<traced.at(0).size();++i)
            require(traced[0][i]==ranked[1][i][0],"Primitive trace changed result");
    } catch(const std::exception& e) { out["error"]=e.what(); }
    return out;
}

J recording(const fs::path& path) {
    J rows=J::array();
    if(path.empty()) return J{{"sha256",nullptr},{"rows",rows}};
    string bytes=read(path,32*1024*1024),line;
    std::istringstream input(bytes);
    int index=0;
    while(std::getline(input,line)) {
        ++index;
        auto r=J::parse(line);
        auto event=r.value("event","");
        if(event!="hypothesis" && event!="exception") continue;
        require(rows.size()<64 && r.at("scene").at("views").size()==10,"Invalid study recording");
        rows.push_back({{"line",index},{"event",event},{"scene",r.at("scene")},
                        {"choice",r.contains("choice")?r.at("choice"):J(nullptr)}});
    }
    require(!rows.empty(),"No physical scout events");
    return J{{"sha256",sha256(bytes)},{"rows",rows}};
}
#include "controller/port.inc"
#include "training/audit.inc"
#include "training/export.inc"
struct Port {
    Controller controller;
    Runtime vm;
    Exchanges exchanges{"development"};
    bool live=false, replay=false;
    int cents=0, seq=0;
    std::ifstream prior;
    std::ofstream log;
    J next, inputs, physical;
    string head;
#include "training/branches.inc"
    void advance() {
        string line;
        next=std::getline(prior,line)?J::parse(line):J(nullptr);
    }
    J append(J row) {
        row["id"]=++seq;
        row["previous"]=head;
        using namespace std::chrono;
        if(replay) row["at_ms"]=next.at("at_ms");
        else row["at_ms"]=duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count();
        if(replay) {
            require(next==row,"Trace divergence at event "+std::to_string(seq));
            advance();
        } else log<<row.dump()<<std::endl;
        head=sha256(row.dump());
        return seq;
    }
    J responses(const J& args) {
        if(replay) {
            require(next.at("event")=="response","Missing recorded response");
            return next.at("outcome");
        }
        string role=args.at(0);
        bool terra=role=="edit";
        auto payload=args.at(2);
        string model=terra?"gpt-6.1-terra":"gpt-6.1-sol",tier=terra?"default":"flex";
        require(payload.at("model")==model && payload.at("service_tier")==tier &&
            payload.at("max_output_tokens")==2048 && payload.at("tools").empty() &&
            payload.at("store")==false && payload.dump().size()<32768,"Unexpected API request");
        if(!live) return J{{"fixture",true},{"text",terra?read(here/"fixture.arti"):
            role=="develop"?inputs.at("fixture").get<string>():"Prioritize fresh bearings and warning distance."}};
        require(cents>=15,"API allowance exhausted");
        cents-=15;
        J context={{"event_id",args.at(1)},{"role",role}};
        if(inputs.contains("search")) context["search"]=inputs.at("search");
        exchanges.begin(payload,context);
        logged_request(payload,context);
        write_data("payload",payload.dump());
        require(std::system("\"$ARTI_PORT/responses\"")==0,"Responses transport failed");
        auto raw=exchanges.response(read("response",262144));
        fs::remove("response");
        auto m=raw.at("model").get<string>();
        require((m==model || m.rfind(model+"-",0)==0) && raw.at("service_tier")==tier &&
                raw.at("status")=="completed","Unexpected model, tier or completion");
        J message;
        for(auto& item:raw.at("output")) {
            if(item.at("type")=="reasoning") continue;
            require(message.is_null() && item.at("type")=="message" && item.at("role")=="assistant",
                    "Expected a single assistant message");
            message=item.at("content");
        }
        require(message.size()==1 && message.at(0).at("type")=="output_text","Expected text");
        J reply={{"text",message[0].at("text")},{"id",raw.at("id")},{"model",m},
                 {"tier",tier},{"usage",raw.at("usage")}};
        exchanges.decision("received",{{"event_id",args.at(1)}});
        return reply;
    }
    J grant(const string& name,const J& a) {
        if(name=="append") return append(a.at(0));
        if(name=="branches") return branches(a);
        if(name=="responses") return responses(a);
        if(name=="check") return check(a.at(0),inputs,a.at(1));
        if(name=="materialize") return controller.prepare(a,replay,seq);
        if(name=="tool") return controller.tool(a,inputs,replay,next,seq+1);
        if(name=="recording") return physical;
        if(name=="score") return score(a.at(0),a.at(1));
        if(name=="diverged") throw std::runtime_error("Failure did not reproduce");
        if(name=="admit") {
            try {
                Runtime isolated;
                isolated.define_score(a.at(0));
                if(!replay) {
                    write_data("candidate.arti",a.at(0));
                    if(std::system("\"$ARTI_PORT/native-check\" >probe.json")!=0)
                        return "Native scout-check rejected the candidate";
                } else if(!next.at("outcome").at(1).is_null()) return next.at("outcome").at(1);
                return nullptr;
            } catch(const std::exception& e) { return e.what(); }
        }
        if(name=="save") {
            string key=a.at(0),source=a.at(1);
            require(key=="proposal" || key=="scout","Invalid artifact");
            auto path=key+"-"+sha256(source)+".arti";
            if(replay) require(read(path)==source,"Saved source differs");
            else write_data(path,source);
            return path;
        }
        throw std::runtime_error("Unknown grant");
    }
    bool run() {
        vm.open_store(replay?":memory:":"episodes.sqlite3","reviewer@progp.test");
        for(auto name:{"append","responses","save"}) vm.allow_request(name);
        J pins=J::object();
        auto bind=[&](string name) {
            auto revision=vm.define(read(here/(name+".arti")));
            pins[revision.name]=revision.id();
        };
        for(string name:{"../develop","../reviewed","../trace","infer"}) bind(name);
        bool developer=inputs.at("task")=="develop";
        bool native=inputs.at("task")=="controller";
        bool search=inputs.at("task")=="search";
        if(search) {
            vm.allow_request("branches");
            for(string name:{"each","../population-race","training/race"}) bind(name);
        } else if(native) {
            controller.lang=inputs.at("language");
            require(controller.lang=="cpp" || controller.lang=="py","Invalid target");
            require(controller.profile(inputs.at("profile_source"))==inputs.at("profile"),
                    "Profile changed");
            for(auto name:{"materialize","tool"}) vm.allow_request(name);
            for(string name:{"controller/revise","controller/stage","controller/develop-controller",
                             "controller/factory"}) bind(name);
        } else if(developer) {
            vm.allow_request("check");
            bind("develop-module");
        } else {
            for(auto name:{"admit","recording","score","diverged"}) vm.allow_request(name);
            for(string name:{"each","scene","generate","physical","candidate","assess","evaluate",
                             "diagnose","../reproduce","revise","../repair","../verify-skill",
                             "../consolidate","../reconsider","../curriculum","study"}) bind(name);
            for(string name:{"probe","score","choice"}) pins[name]=sha256(read(here/(name+".arti")));
            pins["seek"]=sha256(read(loona/"lovely2/progp_skills/exploration/seek.arti"));
        }
        bind("entry");
        vm.world(literal(J{{"pins",pins},{"config",inputs}}));
        auto process=vm.start(string("(entry ")+(search?"race":native?"factory":developer?"develop-module":"study")+" (get now \"config\") (get now \"pins\"))",65536);
        auto step=process.observe();
        while(step.status=="waiting") {
            auto reply=grant(step.effect,J::parse(step.data));
            step=process.reply(step.request,literal(reply));
        }
        require(step.status=="done","Offline workflow failed");
        J result={{"result",J::parse(step.data)},{"events",seq},{"head",head},{"fuel",step.remaining}};
        if(replay) require(next.is_null() && J::parse(read("summary.json"))==result,"Incomplete replay");
        else {
            log.close();
            Audit audit(".",result);
            write_data("integrity.json",audit.report().dump(2)+"\n");
            write_data("summary.json",result.dump(2)+"\n");
        }
        emit(result);
        return replay || result.at("result").at(native?"offline_passed":"verified").get<bool>();
    }
};
}
int main(int argc,char** argv) try {
    umask(0077);
    here=fs::canonical(argv[1]);
    loona=fs::canonical(getenv("LOONA_ROOT"));
    setenv("ARTI_PORT",here.c_str(),1);
    if(argc>4 && string(argv[2])=="--export") {
        Training dataset;
        for(int i=4;i<argc;++i) dataset.collect(fs::canonical(argv[i]));
        dataset.save(argv[3]);
        return 0;
    }
    if(argc>3 && string(argv[2])=="--audit") {
        for(int i=3;i<argc;++i) {
            Audit audit(argv[i]);
            auto report=audit.report();
            if(audit.config.at("task")=="search") {
                int turns=0,unfinished=0;
                for(const auto& branch:audit.rows.at(2).at("outcome")) {
                    turns+=branch.value("calls",0);
                    if(branch.at("status")=="incomplete") ++unfinished;
                }
                report["branch_turns"]=turns;
                report["incomplete_branches"]=unfinished;
            }
            report["run"]=fs::path(argv[i]).filename().string();
            emit(report);
        }
        return 0;
    }
    Port port;
    fs::path out,source,mission,prior,suite,holdout,fixture,world,hil,profile;
    string goal;
    int edits=2,seed=17,from_test=0,branches=1;
    J fixtures=J::array();
    string task="study";
    for(int i=2;i<argc;++i) {
        string option=argv[i];
        if(option=="--live") {port.live=true;continue;}
        require(++i<argc,"Missing option argument");
        if(option=="--out") out=argv[i];
        else if(option=="--replay") {port.replay=true;out=argv[i];}
        else if(option=="--task") task=argv[i];
        else if(option=="--source") source=argv[i];
        else if(option=="--suite") suite=argv[i];
        else if(option=="--holdout") holdout=argv[i];
        else if(option=="--goal") goal=argv[i];
        else if(option=="--world") world=argv[i];
        else if(option=="--profile") profile=argv[i];
        else if(option=="--hil") hil=argv[i];
        else if(option=="--fixture") fixture=argv[i];
        else if(option=="--seed") seed=bounded(argv[i],0,1000);
        else if(option=="--recording") mission=argv[i];
        else if(option=="--prior") prior=argv[i];
        else if(option=="--from-test") from_test=bounded(argv[i],1,10000);
        else if(option=="--edits") edits=bounded(argv[i],0,3);
        else if(option=="--branches") branches=bounded(argv[i],2,4);
        else if(option=="--branch-fixture") fixtures.push_back(read(argv[i],16384));
        else if(option=="--budget-cents") port.cents=bounded(argv[i],0,2000);
        else throw std::runtime_error("Unknown option: "+option);
    }
    require(!out.empty() && !(port.replay && port.live) && !(port.live && !fixture.empty()),
            "Use --out NEW or --replay RUN and select only one provider");
    if(port.replay) {
        fs::current_path(out);
        port.inputs=J::parse(read("inputs.json",262144));
        if(port.inputs.at("task")=="search" || fs::exists("integrity.json")) {
            Audit saved(".");
        }
        if(port.inputs.at("task")=="study") port.physical=J::parse(read("physical.json",262144));
        port.prior.open("trace.jsonl");
        port.advance();
    } else {
        require(task=="develop" || task=="study" || task=="controller","Unknown task");
        require(task=="controller" || (profile.empty() && world.empty() && hil.empty()),
                "Use --task controller with --profile, --world or --hil");
        require(!port.live || port.cents>=15,"A live run needs a budget of at least 15 cents");
        require(!from_test || (task=="develop" && !prior.empty() && source.empty()),
                "Use --from-test with --task develop --prior instead of --source");
        if(source.empty()) source=here/(task=="controller"?"controller/start.cpp":task=="develop"?"diagnose-start.arti":"baseline.arti");
        port.inputs={{"task",task},{"source",read(source)},{"edits",edits},
                     {"live",port.live},{"budget_cents",port.cents}};
        if(task=="controller") {
            require(source.extension()==".cpp" || source.extension()==".py","Use a .cpp or .py controller");
            require(suite.empty() && holdout.empty(),"Use --profile for a controller");
            require(!port.live || port.cents>=15*edits,"Reserve at least 15 cents per allowed edit");
            if(!port.live && edits>0 && !fixture.empty()) port.inputs["fixture"]=read(fixture,16384);
            if(!port.live && fixture.empty()) port.inputs["edits"]=0;
            port.inputs["language"]=source.extension().string().substr(1);
            if(profile.empty()) profile=here/"controller/soccer.arti";
            port.inputs["profile_source"]=read(profile,8192);
            auto contract=port.controller.profile(port.inputs["profile_source"]);
            port.inputs["profile"]=contract;
            if(!contract.at("newton-mm").is_null()) {
                if(world.empty()) world=loona/"experiments/2026-12-24/native/soccer/soc40-branch.usd";
                port.controller.world=read(world,4194304);
                port.inputs["world"]=sha256(port.controller.world);
            } else require(world.empty(),"Profile has no simulation");
            port.inputs["tool"]=sha256(read(here/"controller/tool"));
            port.inputs["hil"]=hil.empty()?J(nullptr):J::parse(read(hil,4096));
            port.inputs["goal"]=contract.at("goal").get<string>()+(goal.empty()?"":" "+goal);
        } else if(task=="develop") {
            J old=J::object();
            if(!prior.empty()) {
                require(from_test && fs::is_regular_file(prior/"episodes.sqlite3"),
                        "Select a compiled test event with --from-test ID");
                old=J::parse(read(prior/"inputs.json",262144));
                require(old.at("task")=="develop","Expected a module run");
                Runtime archive;
                archive.open_store((prior/"episodes.sqlite3").string(),"reviewer@progp.test");
                archive.define(read(here/"inspect.arti"));
                auto event=pure(archive,"(inspect \"development\" "+std::to_string(from_test)+")");
                require(event.at("event")=="test" && event.at("outcome").at("compiled")==true,
                        "Expected a compiled module test");
                if(goal.empty()) goal=old.at("goal");
                port.inputs["source"]=pure(archive,"(source (load "+literal(event.at("effect"))+"))");
                port.inputs["origin"]={{"test",from_test},{"revision",event.at("effect")},
                    {"head",J::parse(read(prior/"summary.json",262144)).at("head")}};
            }
            if(goal.empty()) goal="Return the failing row with fewest primitives, earliest on ties, or None. Each row is [source observation execution failure trace-id]. The execution dict has key primitives. False and zero are failures. Use (best rows score-function), with rows first.";
            if(!port.live) port.inputs["fixture"]=read(fixture.empty()?here/"diagnose.arti":fixture);
            port.inputs["goal"]=goal;
            port.inputs["suite"]=suite.empty() && !old.empty()?old.at("suite"):
                J(read(suite.empty()?here/"diagnose-contract.arti":suite));
            port.inputs["holdout"]=holdout.empty() && !old.empty()?old.at("holdout"):
                J(read(holdout.empty()?here/"diagnose-holdout.arti":holdout));
            require(port.inputs["suite"]!=port.inputs["holdout"],"Provide an independent holdout");
        } else {
            port.physical=recording(mission);
            port.inputs["seed"]=seed;
            port.inputs["pending"]=prior.empty()?J::array():J::parse(read(prior/"summary.json",262144)).at("result").at("pending");
        }
        require(fixtures.empty() || (!port.live && branches>1 && int(fixtures.size())==branches &&
                task!="study" && fixture.empty()),"Supply one local fixture per branch");
        if(branches>1) {
            auto work=port.inputs;
            if(!fixtures.empty()) work["edits"]=edits;
            work["budget_cents"]=port.cents/branches;
            require(!port.live || port.cents/branches >= edits*(task=="study"?90:15),
                    "Reserve the full edit allowance for every branch");
            string id=sha256(work.dump()+std::to_string(Port::millis())+"-"+std::to_string(getpid()));
            port.inputs={{"task","search"},{"work",work},{"count",branches},{"budget_cents",port.cents},
                {"search_id",id},{"source_sha256",sha256(work.at("source"))}};
            if(!fixtures.empty()) port.inputs["fixtures"]=fixtures;
        }
        port.open_run(out);
    }
    return port.run()?0:1;
} catch(const std::exception& e) { std::cerr<<"Offline progp: "<<e.what()<<'\n';return 1; }
