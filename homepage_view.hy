"Server-rendered typography for the Articoder self-edit demonstration."
(import html [escape])
(import re)

(setv style #[css[
:root{--paper:#f7f5ee;--ink:#191f19;--green:#275840;--muted:#555d52;--rule:#c9ccbd;--panel:#192c24;--lime:#d5ee94;--mono:"IBM Plex Mono",Menlo,Consolas,monospace;--serif:"Instrument Serif",Baskerville,"Times New Roman",serif;--sans:"DM Sans",-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
*{box-sizing:border-box}
html{color-scheme:light}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.5 var(--sans);-webkit-font-smoothing:antialiased}
a{color:inherit;text-underline-offset:.24em}a:hover{color:var(--green)}a:focus-visible,button:focus-visible,summary:focus-visible{outline:3px solid #bd661f;outline-offset:5px}
.wrap{width:min(calc(100% - 96px),1240px);margin:auto}
header{display:flex;align-items:center;justify-content:space-between;min-height:83px;border-bottom:1px solid var(--rule)}
.brand{display:inline-flex;align-items:center;gap:11px;text-decoration:none;font:600 29px/.95 var(--serif);letter-spacing:-1.2px}
.sigil{display:inline-grid;place-items:center;background:var(--green);color:var(--paper);border-radius:50%;width:35px;height:35px;font:italic 25px/1 var(--serif);padding-right:2px}
nav{display:flex;align-items:center;gap:28px;font:12px var(--mono)}nav a{text-decoration:none}nav a:last-child{border-bottom:1px solid var(--ink);padding-bottom:2px}
.hero{display:grid;grid-template-columns:minmax(0,.92fr) minmax(0,1.12fr);gap:clamp(32px,5.4vw,90px);align-items:center;padding:clamp(52px,6.3vw,96px) 0}
h1,h2,p,pre{margin:0}
.motto{color:var(--green);font:italic clamp(19px,1.65vw,25px)/1.25 var(--serif);display:flex;align-items:center;gap:13px}
.motto:before{content:"";width:31px;height:1px;background:currentColor}
h1{margin:20px 0 23px;font:normal clamp(66px,7.95vw,120px)/.92 var(--serif);letter-spacing:-.057em}
h1 em{color:var(--green);font-weight:400} .intro{max-width:36ch;color:#414b41;font:clamp(16px,1.35vw,19px)/1.53 var(--sans)}
.source-link{display:inline-block;margin-top:23px;font:12px/1.6 var(--mono);color:var(--green)}
.panel{overflow:hidden;background:var(--panel);color:#f5f5e7;border:1px solid #203529;border-radius:9px;box-shadow:0 6px 0 -2px #d9dccd}
.bar{display:flex;align-items:center;justify-content:space-between;padding:15px clamp(17px,2.2vw,32px);border-bottom:1px solid #435346;font:11px/1.3 var(--mono);color:#c5cebf}
.filename{display:flex;align-items:center;gap:9px}.dot{width:7px;height:7px;background:var(--lime);border-radius:50%}
.panelbody{padding:clamp(21px,2.5vw,36px)}
.panel h2{font:normal clamp(28px,2.65vw,42px)/1.1 var(--serif);letter-spacing:-.035em}
.goal{margin:9px 0 20px;color:#c1cbbb;font-size:14px}
.code,.recurrence pre{overflow-x:auto;font:clamp(12px,1.15vw,16px)/1.65 var(--mono);tab-size:2}
.code{padding:15px 16px;background:#122219;border-left:2px solid #8aa572;color:#edf4df}
.kw{color:#e9bd8c}.num{color:var(--lime)}.paren{color:#a1b19d}mark{border-radius:2px;color:#172618;background:var(--lime);padding:0 2px}
.note{color:#e0e6d9;font-size:14px;line-height:1.55;min-height:2.9em;margin:15px 0}
button{cursor:pointer;border:0;border-radius:4px;background:var(--lime);color:#19301f;font:600 14px/1.25 var(--sans);padding:12px 17px}button:hover{background:#e6ffac}
.arrow{margin-left:14px}.recurrence{margin:0;border-top:1px solid #435346;font:12px/1.5 var(--mono)}
summary{cursor:pointer;padding:14px clamp(21px,2.5vw,36px);color:#d9e3cf}summary:hover{text-decoration:underline}.recurrence pre{padding:0 clamp(21px,2.5vw,36px) 18px;font-size:12px}
.connect{display:grid;grid-template-columns:1fr 1.2fr auto;gap:30px;align-items:center;border-top:1px solid var(--rule);padding:34px 0 44px}
.connect h2{font:normal clamp(32px,3vw,45px)/1.05 var(--serif);letter-spacing:-.045em}
.connect p{font-size:15px;color:var(--muted);max-width:48ch}.setup{justify-self:end;font:12px/1.4 var(--mono);white-space:nowrap}
@media(max-width:850px){.wrap{width:min(calc(100% - 48px),690px)}.hero{grid-template-columns:1fr;gap:32px;padding:38px 0}.intro{max-width:48ch}.connect{grid-template-columns:1fr 1.4fr;gap:14px 24px}.setup{grid-column:2;justify-self:start}.panelbody{padding:24px}.note{min-height:0}.code{font-size:14px}}
@media(max-width:500px){.wrap{width:calc(100% - 36px)}header{min-height:65px}.brand{font-size:25px}.sigil{width:30px;height:30px;font-size:22px}nav{gap:12px;font-size:11px}nav a:first-child{display:none}h1{font-size:clamp(58px,14.5vw,72px)}.hero{padding-top:32px}.panelbody{padding:20px 16px}.code{padding:12px 9px;font-size:12px}.connect{grid-template-columns:1fr;padding:26px 0 38px}.setup{grid-column:1}}
]css])

(setv source-url "https://github.com/dchichkov/progp/blob/main/abstract/self_edit.hy"
      setup-url "https://github.com/dchichkov/progp/blob/main/doc/desktop.md#connect-a-desktop-client"
      recurrence "(let [why (judge form)]\n  (cond\n    (is why None) form\n    (= fuel 0)    (raise (Unsolved form why))\n    True          (prog (edit form why) judge edit (- fuel 1))))")

(defn highlight [code changed]
  (defn token [m]
    (setv word (.group m))
    (cond
      (= word changed) f"<mark>{word}</mark>"
      (.isdigit word) f"<span class='num'>{word}</span>"
      (in word "()[]") f"<span class='paren'>{word}</span>"
      True f"<span class='kw'>{word}</span>"))
  (re.sub r"\b(?:fn|prog|hy\.eval|[0-9]+)\b|[()\[\]]" token (escape code)))

(defn render [stage title goal code changed note next-id button [extra ""]]
  (+ "<!doctype html><html lang='en'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'>"
     "<meta name='description' content='A Lisp coder edits its own source. Run the experiment and connect your Mac to Articoder.'>"
     "<title>Articoder — Who codes the coder?</title><style>" style "</style></head><body><div class='wrap'>"
     "<header><a class='brand' href='/'><span aria-hidden='true' class='sigil'>λ</span>Articoder</a>"
     "<nav aria-label='Main'><a href='#experiment'>Experiment</a><a href='#connect'>Connect <span aria-hidden='true'>↓</span></a></nav></header>"
     "<main><section class='hero'><div><p class='motto' lang='la'>Ars se ipsam emendat.</p>"
     "<h1>Who codes<br><em>the coder?</em></h1><p class='intro'>In Lisp, the coder is a form, too. Give it its own source and a failing test. Watch it change the rule it uses to edit.</p>"
     f"<a class='source-link' href='{source-url}'>Read the original Lisp ↗</a></div>"
     "<section class='panel' id='experiment' aria-labelledby='demo-title'><div class='bar'><span class='filename'><i aria-hidden='true' class='dot'></i>abstract/self_edit.hy</span>"
     f"<span>0{stage} / 03</span></div><div class='panelbody'><h2 id='demo-title'>{title}</h2><p class='goal'>{goal}</p>"
     f"<pre class='code'><code>{(highlight code changed)}</code></pre><p class='note'>{note}</p>{extra}"
     f"<form action='/#experiment' method='get'><button name='example' value='{next-id}'>{button}<span aria-hidden='true' class='arrow'>→</span></button></form></div>"
     f"<details class='recurrence'><summary>Inside (prog form judge edit fuel)</summary><pre><code>{(escape recurrence)}</code></pre></details></section></section>"
     "<section id='connect' class='connect'><h2>Articoder on your Mac.</h2><p>Connect Codex Desktop, or Codex in ChatGPT Desktop, to your Articoder host over SSH. Open a chat with a self-evolving Lisp harness whose own editing strategy is a program.</p>"
     f"<a class='setup' href='{setup-url}'>Set up the SSH remote ↗</a></section></main></div></body></html>"))
