# orchestrator — ユーザーガイド

`orchestrator` スキルの利用者向けガイド。**todolist**（指示のリスト）と各ステップに必要な context をすでに含むドキュメントを読み、各ステップを role-mode の `mode:` / `role:` ヘッダを付けた隔離 subagent ターンとして実行する。LLM 向けの仕様は本スキルの `SKILL.md`（`skills/orchestrator/` 配下）にある。workflow spec の書き方は同じフォルダの `WORKFLOW_SPEC_AUTHORING.md` を参照。run の終了後に頼んだ作業は、別の**後続 run** として扱われる（「run の終了後 — 後続 run」を参照）。（英語版: `USER_GUIDE.md`）

## 何をするか

- todolist + 関連 context を含む1つのドキュメントを受け取る。
- 各ターンは1つの責務だけを担う。**mode**（任意で **role**）を選び、その mode の NEVER/DO ルールを載せたプロンプトを組み立て、**1つの隔離 subagent ターン**として実行する — ステップが別の agent を名指ししない限り run の既定 agent（Pi では `general-purpose`、Claude Code では同梱の `orchestrator-turn`。「ステップの agent を選ぶ」を参照）。ステップは mode、role、model、agent、authority、deliverable が変わる箇所で分割する。複数ファイルや複数ツール呼び出しだけでは分割しない。1ターンにつき 1 mode（role は最大1つ）、混在なし。
- 実行されるのは **autonomous** mode のみ。interactive mode は実行せず、ネイティブ実行の提案として提示する。その項目は plan に `not run` の行として残る。
- 各ターンは deliverable ファイルを書き、後続ターンは先行ファイルをパスで受け取る。
- ステップは `(agent: NAME)` で、そのターンを走らせる agent を名指しできる。plan を示す前に、スキルがその agent の存在を確かめてツールを記録し、plan の表がそれを示す。見つからない agent や、deliverable を書くツールを持たない agent は承認できない（「ステップの agent を選ぶ」を参照）。
- ステップは、ドキュメントの番号付きリストそのままである。リスト行の無い指示は 1 ステップになる。`--plan` を付けると、代わりに **step-design 子**がどんな入力からでもステップを決める。これは読み取り専用の委譲（同梱の agent `orchestrator-step-design`、ツールは `Read`・`Grep`・`Glob`）で、ドキュメントの番号付きリストをそのままステップとして残し（リストの行と行の境界ごとに理由を付ける）、そうでなければ run ディレクトリに `steps.md` としてステップを書く。plan の表が子のステップを全文で、境界ごとの理由とともに示す（「ステップの決め方」）。どちらでも、範囲を絞らない限り、最初の plan にはあなたのリストが求める作業がすべて入る。別のステップや後の run の結果を待つ作業も plan に残り、何を待つかが示され、今すぐ走れる作業の後に置かれる。
- 互いに独立したターンは **並列グループ** として plan に示される。条件は、互いの結果を必要とせず、相手が使うファイルや共有状態に触れず、グループ内で検証・git・インストールを走らせる `execute` ターンが 1 つまで（他の `execute` は plan が名指ししたファイルの編集だけ）であること。グループは、別々の subagent 呼び出しを同時に走らせるハーネス（Claude Code のバックグラウンドターン、Pi の別々の subagent 呼び出し — Pi Studio ホストで 2026-11-28 に計測）では同時に、それ以外では順番に実行される。判断がつかなければ順番のまま。
- `--auto` なしでは、どの plan も、run の台帳から helper が描いた 1 つの **plan の表**として、そのまま貼って提示され、あなたの承認を待つ（「plan の表」を参照）。提示された plan は待ち続け、走らせるよう頼んだときに走る（「提示された plan を走らせる」を参照）。
- plan に足されるターンは無い（終了用のターンも、終了時の検査も無い）。plan の最後のターンが分類され、止まり・待ち・plan の作り直しが開いていなければ、run は `end-report` の表を貼って終わる（「run の終わり方」を参照）。その後、自律 mode の作業を頼むと、新しい表と承認を伴う新しい run が始まる。それ以外の作業は、スキルが無いときと同じようにセッションが行う（「run の終了後 — 後続 run」を参照）。

`--plan` なしでは、構造化されていないタスクをステップに分けることは**しない** — todolist は入力に既に存在している必要があり、その番号付きリストがそのままステップになる。リスト行がまったく無い指示（たとえば短い依頼）は 1 ステップになり、ターンは通常の規則でそこから分割される。箇条書きの行があって番号付きの行が無い文面は、そのままではステップにならない。ステップに番号を振るか、`--plan` で起動すること。`--plan` なら入力は何でもよく（完成した todolist、番号付きのステップが無い spec、1 つの指示）、step-design 子がステップを決める。`steps.md` は入力が述べる作業を組み直すだけで、作業を足さない。後続 run でも、作業を頼まれ、渡された入力のどれにもステップ一覧が無いとき、子が有効な workflow spec の推奨列の上にステップを組むことがある。

## いつ使うか

todolist を含む設計ドキュメント・plan・handoff を指し、mode ごとに orchestrate / run / execute するよう依頼する。典型的なトリガー:

```
path/to/plan.md に orchestrator を使って
```

## 前提 — Step 0 ゲート

生成の前に入力をゲートし、以下の場合は**リジェクト**する:

- 指示・ステップ・todo が 1 つも無い、
- ステップが曖昧で mode にマップできない、
- ステップ実行に必要な context が欠けている。

リスト行の無い指示は 1 ステップで、1 つめには当たらない。残りの 2 つに当たるかは orchestrator の判断なので、同じ入力が、ある起動では通り、別の起動では止まりうる。リジェクト時は何が欠けているかを名指しし、十分な todolist の提供を求める。2 つめか 3 つめでリジェクトしたときは、`--plan` で起動すれば質問から始められることを添える。ギャップを推測で埋めない。別のステップや後の run が生む結果は欠けた context ではなく前提であり、その作業は plan に残る。

**`--plan` のとき**も、1 つめはリジェクトする。残りの 2 つは依頼の全体について読む — どんな作業を頼まれたか、どの作業かを orchestrator が読み取れるか — そして、リジェクトの代わりに質問になる: 欠けているものを名指しして待つ。この時点で run ディレクトリはまだ無い。あなたの次のメッセージは回答として読まれ、同じ起動を（フラグも含めて）続ける。起動メッセージと回答は `request.md` に写され、step-design 子がそれを読む。依頼がまだ通らなければ、もう一度聞く。作業の分け方は質問しない: 子が、決まらない点をステップを止める条件としてステップに書く。`--plan` なしで、どの入力にも無いステップを持つのは、workflow spec の上に組む後続 run だけ（「run の終了後 — 後続 run」を参照）。

**headless で起動する場合の前提が 1 つある**（`claude -p`、ラッパースクリプト、入れ子 run）。ゲートの前に、スキルはどのハーネス上に居るかを判定する小さなシェルコマンドを 1 回実行する。Claude Code ではこのコマンドに許可が要り、対話セッションならその場で承認できるが、**headless は尋ねる相手が居ないため拒否され、run はそこで止まる**。その run が読む設定でこの 1 コマンドを許可するか、`--allowedTools` で渡すこと。正確な文字列は `references/harness-cc.md` にある。ただし、これで足りるとは限らない: ターン watchdog の起動コマンド（`exec bash …/watchdog.sh …`）は、完全一致の allow rule があっても `--permission-mode default` と `acceptEdits` で拒否され（Claude Code 2.1.318、2026-11-06、各 1 回）、`--permission-prompts none` でも拒否された（2.1.286、2026-10-02、1 回）。その run は最初のターンで `blocked` になる。`--permission-mode auto` では実行され、run は完走した（headless と対話で各 1 回）。Claude Code では再投入ゲートのスクリプトも `node` で動き、`node` が無ければ中断したターンは再実行されない。通常の対話実行では何もしなくてよい。

**子セッションの中では動かない。** Step 0 の前に、スキルは自分が、別のセッションから委譲された子セッションとして動いていないかも確かめる。子であれば、そこでは動けないと報告して止まる。子に渡された他のタスクは続き、子にこのスキルの実行を求めるタスクがあっても結果は変わらない。子が他のスキルを読むことは妨げない。Pi では、ホストの `delegation_contract` の答え（その `scope`）でこれを確かめる。その呼出しが失敗するか `scope` が読めなければ、run は止まってあなたに引き渡され、このツールが無い Pi セッションは、それを名指しして `blocked` で止まる。Claude Code にはこのツールが無く、そちらでは確認は何もしない。Claude Code の子の中でスキルを止めるのは、その子に `Agent` ツールが無いことである: 全ターンが動く agent がそれを外しており、`Agent` の無いセッションは何も委譲する前に `blocked` で止まる。Claude Code の子は、fork するスキル（`context: fork`）を通せば subagent を起動できる。その経路は塞がれておらず、「ステップの agent を選ぶ」が受け入れたリスクとして記す。`ORCHESTRATOR_DEPTH` が設定されたセッションも、その場で止まる。

## 起動 — フラグ

| フラグ | 効果 |
|---|---|
| _(なし)_ | turn plan を提示し、実行前に承認を待つ。承認は実行コマンドである（「提示された plan を走らせる」を参照）。plan がすでに提示されて待っている入力なら、新しく作らずその plan をもう一度示す。 |
| `--auto[=N]` | 承認ゲートを飛ばし、plan が確定済みの内容について全ターンを承認なしで実行する。実行時に新たに導出した model・thinking の解決（自然言語・略称・別名・接頭辞・系列）は利用者の明示承認が必要 — headless では開始前に停止して解決内容を見せる（step-design 子自身の model も同じ）。step-design 子が書いたステップ（`--plan` と `--auto` の同時指定は `blocked` なので、`--auto` で乗るのは作り直した plan のものだけ）は、文書自身のステップと同じく `--auto` に乗る。誰も読まないので、そのステップのターンのプロンプトがそれを述べる。plan が提示されて待っている入力への `--auto` つきの起動は、plan を作らずその plan を走らせる（「提示された plan を走らせる」）。`<ws>/tmp/runs/` に同じ todolist の承認済みの run があれば、終わっていても、最初のターンの前に `needs-human` で止まる（対話で実行するか、別の workspace から実行する）。後続 run は `--auto` を引き継がない。`N` は承認を待たずに進める plan の数: 最初の plan と、回答が残りのステップを変えたために作り直された plan を最大 N 回まで（`--auto` だけなら N = 2、`--auto=0` は最初の plan だけ、`--auto` が無ければすべての plan が待つ）。上の制限（完全一致でない model・thinking の解決、`plan-table --auto` の停止）は作り直した plan にも同じく当たる。model 解決が変わって作り直された plan は常に承認を待つ。orchestrator は `--auto` の語を run index の `auto:` 行に写し、数えるのはコード（`auto-budget`、`plan-change`）。数を使い切った後に承認しても、数は戻らない。 |
| `--plan` | どんな入力からでも（完成した todolist、番号付きのリストが無い spec、1 つの指示）step-design 子にステップを決めさせ、そこから plan を作る。plan にできないほど曖昧な依頼には、リジェクトの代わりに質問する（「前提 — Step 0 ゲート」を参照）。そのうえで、`--auto` なしのときと同じく提示して止まる: plan はその run ディレクトリで待ち、後の実行コマンドがそれを走らせる（このセッションでも、run ディレクトリを名指しすれば別のセッションでも）（「提示された plan を走らせる」を参照）。同じ入力の plan がすでに待っているときは、新しい run ディレクトリに新しい plan を作る。`--plan` と `--auto` を同時に指定すると、何も書かれる前に run は `blocked` で止まる。後続 run には引き継がれない。 |
| `--roles` / `--roles=always` | 各ターンに適合する role を推論して付与する。デフォルト: role は推論しないが、todolist に明示された role は honor する。 |
| `--workflow=<name>` | workflow spec（`workflows/<name>.md`）をタスク種別のガイダンスとして読み込む。todolist 内で spec 名を宣言しても同様に honor される。デフォルト: spec なし — todolist の指定どおりに実行。後続 run は、どの入力にもステップ一覧が無いとき、この spec の推奨列の上にステップを組むこともある。 |
| `--model=<ultra>,<pro>,<basic>` | 起動プロンプトに自由文で書ける model 要求の、短い書き方。3 つの値なら位置で（`ultra`、`pro`、`basic`）、1 つなら run 全体に当てる。「`--model` で model を指定する」を参照。デフォルト: 指定なし。 |
| `--decider=human\|llm` | `needs-decision` の分岐に誰が答えるかだけを決める（分岐の元の指示を誰が書いたかには依らない）。デフォルトは `human` — すべての分岐を提示し、run はステップ境界で止まって回答を待つ。`llm` は挿入された `review-dev` ターンが答える。回答は答えるだけで、ステップは書かない。後述の decision ループを参照。 |

`--agent` フラグは無い: agent はステップごとに `(agent: NAME)` で、または起動プロンプトの自分の言葉で指定する（「ステップの agent を選ぶ」を参照）。

フラグは意図的に `--` 形式を使う。`mode:` / `role:` のコロン接頭辞は使わない（role-mode フックに捕捉されるため）。起動メッセージにある `mode:<自律 mode>` のトークンはフラグではなく、セッション自身にその作業を行わせる指定である（「run の終了後 — 後続 run」を参照）。ターンへの委譲を求める起動とは両立しないので、run は plan の承認の前に `blocked` で止まり、そのトークンを引用する。

後続 run は、元の起動の `--workflow`・`--decider`・`--roles` を引き継ぐ（「run の終了後 — 後続 run」を参照）。

## Mode

**Autonomous**（subagent ターンとして実行）: `survey`, `plan`, `execute`, `debug`, `review-process`, `review-dev`, `review-doc`、および明示指定のみの `auto-plan`, `auto-survey`, `auto-execute`。エイリアス: `implement` → `execute`。

**Interactive**（実行しない — ネイティブ実行の提案として提示）: `ask`, `discuss`, `brainstorm`, `organize`, `explain`。これらは autonomous subagent には提供できない、人間とのライブなやり取りを必要とする。

interactive なやり取りを始めるのはあなたで、orchestrator は始めず、その項目の作業を代わりに行わず、提案に実装を書き込まない。interactive 項目へのあなたの回答は次の plan の入力であり、実行の指示ではない。

mode は hybrid で決定: ステップが mode を名指ししていれば honor、なければステップ内容から適合 mode を推論する。

## ターンごとの effort・model・thinking

`references/execution-profiles.md` は `basic`、`pro`、`ultra` を harness ごとの
model へ対応付ける。これは必須の skill 既定 binding であり、3つの model 要求元の
最後に置かれる（delegation contract の model 要求源の節参照）。委譲はホストの native subagent 経路だけを通る（CLI や自由 shell への迂回はせず、restart judge も同じ）。
orchestrator はどのターンを委譲する前にも、その経路が利用可能かを読み、
`unavailable`（または model を固定できないビルド）なら、ホストの理由を引用して委譲前に run を停止する。
許可状態は読まない: 子が親より広い権限を持たないのは、この経路がホストのガードを子へ運ぶためであり、
呼出し時の拒否は事後に分類する（`blocked`）。

todolist の各ステップには、最初の物理行（ordinal があればその後）のどこかに
`(model: VALUE)`、`(effort: basic|pro|ultra)`、`(thinking: LEVEL)` を各最大1つ、
`(workflow-step: ID)` を最大1つ、`(pj: NAME|none)` を最大1つ、`(agent: NAME)` を最大1つ（後述の
「taskflow プロジェクト対応（任意）」を参照）置ける。継続行は task text である。空の値、
重複キー、不正な effort または thinking level、active workflow に無い ID、active workflow 内の重複 ID、
または解決できない project は、承認または delegation の前に
run を `blocked` にする。認識された metadata は残りの instruction を分類する前に除去し、
そのステップから分割された全ターンへコピーする。分割した責務ごとに異なる明示値が必要なら、
番号付きステップを分ける。

effort はまず次の順で決まる:

1. `(effort: VALUE)` — source `step-effort`。
2. `(workflow-step: ID)` はちょうど1つの一致する active workflow 行だけを選ぶ。重複 ID は block する。pin された
   `basic`、`pro`、`ultra` の cell は source `workflow-effort` を使い、`(infer)` は
   最終 instruction の分類に委ね source `inferred-effort` になる。
3. 明示 effort、bound pin のいずれも無い場合、orchestrator は最終 instruction を
   `basic`、`pro`、`ultra` に分類する。不明なら `pro` を使う。

model 要求は別に採用される。優先順位は: 実行時プロンプト（run 全体・ステップ単位・
effort 単位の指定 — ステップの `(model: VALUE)` も、今回の実行対象として指定した
入力文書から正規化された実行時要求であり、`--model` の値もこれに当たる）→ 実行環境の子エージェント用モデル設定
（`absent` / `unset` のときだけ下位へ落ちる。`invalid` や観測不能は黙って置き換えず
run を停止する）→ skill 既定の profile（要求がステップ metadata 由来なら source
`step-model`）。effort を不要にする解決済み model があるターンの effort は `null` になる — `--model` の 3 値のように effort が枠を選ぶ要求や、自身の `(model: …)` が負けたステップでは、effort は通常どおり決まる。文書内の引用、
過去 run の記録、成果物での言及は要求ではない。plan の表はターンごとに、model 要求の出典と
元の文言・適用範囲、解決先、各ターンの期限を見せる。

workflow 行が sequence position、mode の一致、semantic similarity で自動的に bind されることは
ない。挿入される debug と llm-decision ターンだけが、policy で選ばれた `ultra` effort を
source `policy-effort` として使う。profile、mapping、pin の欠落または不正は `blocked` で停止し、
harness default や effort 間 fallback は無く、壊れた profile を上位指定が隠すこともない。

`--auto` なしで応答者がいない run は、plan の提示で終わる。

### plan の表

`--auto` に乗らない plan — `--auto` なしならどの plan も、後続 run の plan は常に、回答が残りのステップを変えた後に作り直した plan は `--auto` が進めない限り（「Decision ループ」を参照） — は、orchestrator 自身では書かない 1 つの表として示される。まずステップを決め（「ステップの決め方」を参照）、次に run の台帳と証跡ファイル（承認記録はまだ無い）を書き、さらに `plan-table`（`scripts/delegation_plan.js`）を走らせる。この helper がそれらから表を描き、run ディレクトリに `<plan id>-table.md` として保存して出力する。orchestrator はその出力を書き換えずに貼る — 要約しない、並べ替えない、セルの文言を変えない。

1 行が 1 ターンで、分割されたステップは番号を繰り返す。interactive 項目は、ターン欄が `—`、mode 欄が `<mode> / not run` の行になる。自律 mode の作業でないステップは、文脈がそう求めるときにセッション自身が行うこともある（**親の step**）。その行は mode と role が `— / —`、`Route / Deadline` が `parent / —` で、plan の承認がそれも覆う。run の終わりの行は無い: それを報告するのは helper で、それを走らせるターンは無い（「run の終わり方」を参照）。列は次のとおり:

| 列 | 内容 |
|---|---|
| `#` | ターンの key。 |
| `Step` | 項目番号と、項目の最初の行。 |
| `Mode / Role` | ターンの mode と role（無いときは `—`）。mode の出所がその後ろの丸括弧に入る: `step`（ステップの文面または `request.md` が名指ししている）、`inferred`（orchestrator が選んだ）、`policy`（挿入されたターンの）。`execute (inferred) / —` のように示す。 |
| `Agent` | plan がそのターンに記録している agent とその出所: 名指しした agent は `NAME (runtime) [scope]`、既定は Pi では `general-purpose (skill)`、Claude Code では `orchestrator-turn (skill)`。agent の記録がそう示すときは、続けて `— not found`、`— cannot write deliverable`、または Claude Code では `— can delegate` が付く。 |
| `Effort` | effort とその出所。 |
| `Model` | 解決した model と粒度、要求の元の文言・ source・適用範囲。 |
| `Thinking` | thinking の状態・値・ source・文言。 |
| `Route / Deadline` | 委譲の経路とターンの期限。 |
| `Project` | ターンの project とその出所（無いときは `none (default)`）。 |
| `Group` | 並列グループの順位。グループが記録されていなければ、ターンを 1 つずつ順に。 |
| `Split reason` | そのステップの前の境界の理由。step-design 子が付けたとおりに示す（`deliverable: …`、`context: …`、`parallel: …`、`deadline: …`、`user: …`）。`parallel` の理由には、相手（理由の先頭の番号のステップ）が同じグループか否かを `[same group]` または `[different group]` で添える。ドキュメントの記述や workflow の行が違うところは `none needed (…)`、あなたが編集した `steps.md` は `edited by the user`、最初のステップと、子なしでそのまま使ったリストは `—`。 |

表の下に helper が `Source:`（todolist の出所。セッションのタスクなら紐づけの時刻と過去の run。step-design 子が書いたステップなら、その `steps.md` と、書き起こした元のドキュメントとその番号行の数）、`Same todolist:`（`<ws>/tmp/runs/` にある他の run ディレクトリのうち、承認済みの plan が同じ todolist の文面（`steps.md` なら、書き起こした元のドキュメントの文面）を持つもの。無ければ `none`。それらが出た表を承認することが、それらを承知のうえで進める確認になる）、`Agents:`（名指しされた各 agent の定義・ツール・警告。どのターンも名指ししなければ `none`）、`Ignored metadata:`（前の run の deliverable にあって要求としては取らなかった記述。`steps.md` なら、どのステップにも持ち越されなかった元のドキュメントの記述）、そして最後に、step-design 子がステップを書いたときは `Steps:`（全ステップに共通のブロックがあればそれを先頭に、続けて表の行は各ステップの最初の 1 行しか示さないので、全ステップを全文で）を、全ステップに共通のブロックを持つドキュメント（「ステップの決め方」を参照）では `Common to every step:` とそのブロックを書く。その下に orchestrator 自身の行として `Failure & decision policy:`、`Constraints:`、`Warnings:`、plan の走らせ方が続く。`Warnings:` は、後で走るステップの結果を述べる、または記録するステップも名指しする。そのステップの文面と番号は変えないが、plan はそれを `Group` 列で後ろに置くことがあり、表がそれを示す。`Warnings:` に、ステップが求めることの一部をやらない、とは書かない。権限・入力・前提が無くて plan がその部分を満たせないときは、その部分に独立したステップを置くか、表を示す前にその 1 点を orchestrator があなたに尋ねる。

`Same todolist:` は todolist の文面の完全一致で比べるので、同じ作業を別の言葉で書いたものや、同じ Next Steps をタスクファイルの名指しとセッションのタスクの 2 通りで入力したもの、別の workspace の run は出ず、出た run がまだ走っているかも示さない。表を描いた後に同じ todolist の別の run が承認されたとき（並行するセッション）は、run は最初のターンの前に `needs-human` で止まり、その run を名指しする。同じ文書でもう一度起動すると、その run が表に出る。

表はあなたが読むための写しである。digest は持たず、あなたの承認を plan に結び付けるものでもない。承認前に変更を求めると、変更後の plan は新しい run ディレクトリに書かれて新しい表が示される。見せた表を編集することはしない。同じ発言が承認も兼ねるとき（「2 と 3 を並列に、あとは承認」）、ステップとその文面があなたの見たものと同じで、違いが求めた変更とその帰結（ターン番号、グループ、ターンごとの制約）だけなら、新しい表を何が変わったかの 1 文とともに示し、同じ返答の中で run を始める。それ以外の違い — 新しい警告、`Same todolist:` 行の新しい run、完全一致でないモデルや thinking の選択、求めていない行やセル — があれば、それを示してあなたを待つ。ステップそのものの変更（まとめる、分ける、言い換える、外す、並べ替える）をあなたが言葉で求めたときは、新しい run ディレクトリで step-design 子がこれを行い、`Steps:` が全文で示し、同じ発言が承認も兼ねていても、必ずあなたの次の発言を待つ（往復が 1 回増える。「提示された plan を走らせる」を参照）。`plan-table` が入力を拒否したとき（記録の欄の欠落、どのターンにも当たらない項目、project 行や group 行に 1 回も現れないターンや 2 回以上現れるターン、使える記録を持たない名指し済みの agent）は、run は承認前に `blocked` で止まる — orchestrator が代わりに表を手で書くことはしない。`--auto` で進める plan は提示しない。表を貼るのはプロンプト層の規則である: helper は自分の出力を欠落なく保つが、要約してしまうことは防げず、表の下に親が書く行も落とされうる。

### ステップの決め方

ステップとは、子セッション 1 つ分の作業である。子は何も持たない状態から始まり、入力を読み、作業をして、1 回報告する。作業が小さくても、セッションごとに時間と context の固定費がかかる。節で組んだドキュメントや、1 行に 1 コマンドを並べたドキュメントでは、番号行をすべてステップにすると、ターンが数十個になりうる。

`--plan` なしでは、ステップはドキュメントの番号付きリストそのままで、リスト行の無い指示は 1 ステップになる: 子は走らず、境界の理由も求めず、`Split reason` 列は `—` になる。

ドキュメントのリストをそのまま使うとき、最初の番号行より前の文は通常の文脈で、どのステップにも入らない。ただし、そこにある空行でも見出しでもない最初の行がちょうど `Common to every step:` であれば、その後ろから最初の番号行までの行は全ステップに共通の規則になる: すべてのターンのプロンプトがそれを持ち、plan の表がほかの行の下にそれを示す。たまたまその行で始まるドキュメントでも、その文がすべてのターンに写される。

次の 4 つの場面では、代わりに **step-design 子**がステップを決める（orchestrator が決めることはない）。これは、helper の `scripts/step_design.js` が組み立て、その返答を検査する、読み取り専用の委譲 1 つである。`plan` mode の依頼と同じ計画の作業を、orchestrator の代わりに子が行う。ターンではない: 台帳には載らず、plan を示す前に走り、その前に表も承認も置かれない。その記録は run index の散文にある `step-design:` の 1 行で、orchestrator は子の記録も返答ファイルも読まない。

**いつ走るか。** 次の 4 つの場面だけで、それぞれを場面のフラグで helper に伝える（ちょうど 1 つ。無い、または 2 つなら拒否される）:

- 起動に `--plan` があるとき（入力によらない）
- 回答が残りのステップを変えた後で作り直す plan
- workflow の上に組む後続 run
- plan の提示の後に、あなたが言葉で求めたステップの変更（`--plan` なしで作った plan に対しても）

それ以外では、リストをそのまま使う: `--plan` なし、または `--auto` の起動、リストがあなたのものか前の deliverable のものである後続 run、セッションのタスクの Next Steps、`stale-plan` のターンの後で作り直す plan。

**何を決めるか。** 子は次のどちらかをする:

- **ドキュメントの番号付きリストをそのままステップとして残す**（リストがすでに合っているとき）。リストの行と行の境界ごとに理由を付ける。helper はその理由を run ディレクトリの `split-reasons.md` に保つ。番号付きリストの無いドキュメント（箇条書きだけのものなど）はこの形では残せない: そう答えた返答は受け取られず、1 回きりの起動し直しを使う（下）。
- **ステップを書く。** helper がそれを run ディレクトリの `steps.md` として保存する。このファイルをあなたも orchestrator も書かない。各ステップは、そのステップと、それが名指すファイルだけを持つ子が実行できる程度に完結していて、あなたのリストが求める作業をすべて含み、求めていない作業は含まない。全ステップに共通する規則は、リストの前に、最初の行を `Common to every step:` として 1 度だけ書く。plan は `Steps:` の先頭にそのブロックを示し、すべてのターンのプロンプトがそれを持つ。

**境界ごとの理由。** 2 つのステップを分けてよいのは次のいずれかの理由があるときだけで、境界の後のステップの最初の行に `(split: deliverable|context|parallel|deadline|user)` と書き、そのすぐ下に `split-reason:` の行を置く:

| 理由 | `split-reason:` の行に書くもの |
|---|---|
| `deliverable` | `new: <name>; previous: <name>` — 異なる 2 つの名前。 |
| `context` | 任意の文。 |
| `parallel` | 並べて走らせる相手のステップの番号で始める。その後ろに出てくる番号は相手として数えない。 |
| `deadline` | 秒数。 |
| `user` | あなたの依頼（run ディレクトリの `request.md`）にある言葉を、ASCII の二重引用符（`"…"`）か「」で引いたもの。曲がった引用符と、空白だけの引用は拒否される。 |

2 つのステップで、ドキュメント自身の記述が違う（`(model:)`・`(thinking:)`・`(agent:)` が違う、ドキュメントのステップから取った `(effort:)` が両方で違う）か、workflow の行が違う（`(workflow-step:)` の ID が違う）ときは、理由は要らない。mode の違いは理由にならない。plan の表の `Split reason` 列が各理由を示す。workflow が有効なら、ステップは spec が挙げる ID を `(workflow-step: ID)` として持てる。同じ ID が 2 つのステップに付くのは、その 2 つが隣り合い、間に理由があるときだけ。

**どう起動されるか。** その model は effort `ultra` で、ターンと同じように解決する。完全一致でない解決は、先にあなたの承認が要り、`--auto` でも同じ。headless なら `needs-human` で止まって解決内容を見せる。agent は同梱の読み取り専用の `orchestrator-step-design`（ツールは `Read`・`Grep`・`Glob`。「ステップの agent を選ぶ」を参照）で、起動ごとに、子を最初に起動する前に 1 回確かめる。見つからない、または他のツールを持つ定義なら、承認の前に run は `blocked` で止まる。すべてのツールを持つ `general-purpose` として起動することは決してない。

- Pi では `subagent` の呼出し 1 つで、`contextMode: inherit`（子はこの会話を受け取るので、あなたが述べた制約が届く）と `nested: false` を付ける。子があなたの最後の依頼を自分のタスクと取り違えることがある。そのとき返答にブロックが無く、もう 1 回だけ起動し直される。
- Claude Code ではバックグラウンドの `Agent` 呼出しで、watchdog の下に置く。子は会話を見ないので、orchestrator は、ステップに関わるあなたの言葉とこの会話の事実を引用した（引用だけの）ファイルを run ディレクトリに書き、それを子に渡す。

呼出しが終わると、helper は何よりも先に、子が実際に持っていたツールをホスト自身の記録から読み、読み取りツール以外を持っていた子の返答は受け取らない（Claude Code ではホストが加える `advisor` は受け入れる）。ほかの理由で受け取られなかった返答は、その理由を付けてもう 1 回起動し直す。この起動は 1 回目と同じドキュメント・場面・決定のファイル・workflow spec を繰り返し（helper はそれ以外を拒否する）、その次の起動は拒否され、run は返答ファイルを名指しして `needs-human` で止まる。読み取りツール以外を持っていた子、またはツールを読めなかった子は、run を `blocked` で止める: helper はその拒否を返答ファイルに記録し、起動し直しを拒否する。1 回目の返答を読む前（その子のツールはまだ確かめていない）の起動し直しも、同じく拒否する。そうした子は書いたり委譲したりしている可能性があるので、誰かが plan を作り直す前に作業ツリーを確かめること。

承認は、表とステップをまとめて 1 回で行う。`Source:` はドキュメントの番号行の数を、`Steps:` は全ステップを全文で、`Split reason` は各境界の理由を、`Ignored metadata:` はどのステップにも持ち越されなかった `(model: …)`・`(thinking: …)`・`(pj: …)`・`(agent: …)`・`(workflow-step: …)`・auto-* の記述を示す。helper が検査するのは形であって判断ではない — すべての境界に正しい形の理由があること、ステップの中に見出しが無いこと、ドキュメントに無いそれらの記述を足していないこと、spec が挙げる workflow の ID であること、ステップ数が合っていること。理由が事実か、ステップがあなたの作業やステップを止める条件をすべて残しているか、ドキュメントが求めていない作業を足していないかは検査されない。承認する前に、あなたが `Steps:` と見比べて確かめる。この検査が増やすのは分割への条件だけなので、まとめる方向に偏る。大きくまとめすぎたステップは期限に当たることがあり、その場合 run は `needs-human` で止まる。

作り直した plan で step-design 子が書いたステップは、文書自身のステップと同じく `--auto` に乗る。そのとき誰もそれを読まないので、そのステップのターンのプロンプトがそれを述べる: ドキュメントが求める作業は承認されており、求めていない作業は承認されていない。これで、足された作業に子が気づいたときだけ、そのターンの子は止まる。落とされた作業は何にも現れない。作り直した plan では、その文が名指すドキュメントは残りのステップのファイルで、あなたの回答が足した作業はそこに無い。そのため、ターンの子がその作業を承認されていないと読み、`needs-human` で止まることがある（測っていない）。

**リストをそのまま使うことの代償。** `--plan` なしでは、細かい番号行の多いドキュメントはその数だけのターンになり、リスト行の無い大きな指示は 1 ターンで走り、期限内に終わらなければ `needs-human` で止まる。まとめ直すにも分けるにも `--plan` を使う。番号付きのリストが無い spec を複数のステップで走らせるには、`--plan` の起動と実行コマンドの 2 回が要る。完成したリストに `--plan` で作った plan が提示された後、同じ入力をフラグなしで起動すると、その plan がもう一度示され、リストをそのまま使う plan は作られない。質問で止まった `--plan` の起動は run ディレクトリを残さず、headless ではそこで run が終わる（Step 0 のリジェクトと同じ）。あなたの次のメッセージが回答ではなく新しい起動と読まれると、`--plan` は失われる。

### 提示された plan を走らせる

`--auto` に乗らない plan は提示され、そのターンで終わる。誰も答えられない場合でも、それが正しい結果であり、あなたの承認は書かれない。plan は run ディレクトリで、表のファイルと**提示済みの印** `<plan id>-presented`（提示するために表を描くとき `plan-table` が書く）を持って待つ。`--plan` の起動は、step-design 子がステップを決めた後、必ずここで終わる。

**実行コマンド。** plan は、それを走らせるよう頼むあなたのメッセージで走る:

- 提示、または再提示への返答（承認と同じように読む）。
- 同じセッションの後のメッセージで、その plan を走らせるよう頼むもの。
- 別のセッションでは、plan の run ディレクトリを名指しするメッセージ。そのセッションが自分で harness の確認を済ませた後で、plan のものと違う harness や workspace なら `blocked` で止まる。

実行コマンドの中の `--auto` は何も変えない: 承認は `user-plan` である。メッセージがどの plan を指すのか、または plan を走らせるよう頼んでいるのかが分からないときは、orchestrator は plan をもう一度示して待つ。走らせるときは、helper の `start-run` が実行の印 `<plan id>-started` を書く。提示されたことのない plan、2 回目の開始、表を描いた後でドキュメントや `steps.md` が変わった plan の開始は拒否され、`dispatch-check` は実行の印が無い run の最初のターンを拒否する。

**同じ入力でもう一度起動したとき。** plan を作る前に、orchestrator は helper の `plan-state` に、その入力の plan がすでに待っているか（`state=presented`）を尋ね、そこに記録された起動設定を今回の起動と見比べる。比べるのは `--workflow`、`--decider`、`--roles`、`--model` と、自由文の model・thinking・agent の依頼の言い回しである。`--plan` と `--auto` は記録するが比べないので、`--plan` の起動が作った plan は、フラグなしの起動でもう一度示され、`--auto` の起動で走る:

- フラグ無しなら、その plan をもう一度示す（表が変わっていれば、新しい run ディレクトリで plan を作り直す）。
- `--auto` なら、この起動を承認として、その plan を `user-plan` として走らせる。`--auto` 自身の検査（完全一致の解決、`plan-table --auto` の停止）はもう一度は行わない。run はその plan 自身の `auto:` 行を使い、この `--auto` はそれを変えない: 待っている plan の行は `auto: none` なので、その run から作り直す plan はどれもあなたの承認を待つ。
- `--plan` なら、新しい run ディレクトリに新しい plan を作る。

`state=none`、または起動設定が違うなら、待っている plan は無いので新しく作る。`state=edited` はあなたがその `steps.md` を編集したことを表す（下）。

**変更を頼むとき。** 提示された plan は決して編集しない。変更は新しい run ディレクトリの新しい plan で、ここに書いたものを除き、もう一度提示する:

- ステップの変更を言葉で頼んだ: 新しいディレクトリの `request.md` には、前の run の `request.md` の中身に続けてあなたの依頼を、どちらも変えずに写し、最初の plan が子なしで進んでいた場合でも、そこで step-design 子を起動する。子は、提示した表もあわせて読むファイルとして受け取る。plan を提示してあなたの次の発言を待ち、同じ発言が承認も兼ねていても待つ。
- plan の `steps.md` を編集した: `step_design.js copy-edited` で新しい run ディレクトリに写し（表は `edited by the user` と示す。境界の印も理由も、形も含めて検査しないが、`steps.md` のほかの検査はそのまま効く）、その写しから plan を作り、提示済みの plan と `plan-compare` で比べる（ターンの文面と plan id を除く、ターンのすべての欄を比べる）。2 つがステップの文面だけで違うなら、走らせるよう頼んだメッセージが新しい plan の実行コマンドになり、同じ返答の中で run を始める。そうでなければ違いを並べ、plan を示して待つ。
- 入力ドキュメントが変わった: plan を捨て、最初から作り直して提示する。
- セッション自身に作業を指定した（「run の終了後 — 後続 run」を参照）: plan は承認されないまま残り、後の実行コマンドでまだ走らせられる。
- それ以外の変更: 承認も兼ねるメッセージについて、上の「plan の表」にある規則。

保証されないこと: 提示済みの印が示すのは、表が提示のために描かれたことであって、あなたがそれを読んだことではない。だから、再提示への承認は、どう提示されたかに関わらず plan を走らせ、断った plan は再び示される。メッセージが実行コマンドかどうか、起動設定が合っているかは、orchestrator の読みである。`start-run` の後でセッションが死ぬと、走らない plan が残り、それは作り直される。

### `--model` で model を指定する

`--model=<ultra>,<pro>,<basic>` は、起動プロンプトに自由文で書ける model 要求の別表記である。新しい規則は足さない。各値は、その文字列を自由文で書いた場合と同じものとして扱われる — 名前の照合も承認も `--auto` の制限も同じ。

```
orchestrator --workflow=dev --model=gpt-6.2-sol,sonnet,haiku
orchestrator --model=gpt-6.2-sol:xhigh,gpt-6.1-terra:xhigh,gpt-6-luna:high
orchestrator --model=sonnet
```

| 値の数 | 意味 |
|---|---|
| 3 | 位置で `ultra`、`pro`、`basic`。各ターンは、自分の effort の値を使う。 |
| 1 | run 全体: 3 つの effort すべてにその値。 |
| 空の枠（`a,,c`） | その effort は flag で指定なし。下位の source（実行環境の設定、次いで skill の profile）に落ちる。 |
| 2、4 以上、または無し（`--model=`、`,,`） | 不正: run は計画承認の前に `blocked` で止まる。 |

orchestrator は位置を自分で数えない。`scripts/split_model_flag.js` が文字列を分割し、3 つの枠を書かれたとおり返す。名前が実在するかは検査せず、それは自由文のときと同じくホストの resolver が見る。flag の枠は実行時要求として記録される: `selection.source` は `runtime`、`scope_ref` は `invocation:--model:<effort>`（3 つの値）または `invocation:--model:run`（1 つの値。effort は `null`）。入力文書の `(model: …)` は flag に負ける。負けたステップの effort は、通常の順で決まる。flag と自由文の model 指定を同じ起動プロンプトに両方書くと不正で、指す対象が重なるかどうかに関わらず承認前に `blocked` で止まる。値の順序を逆に書いても検出されない: どの effort がどの model になったかは plan の表だけが示し、`--auto` では誰もそれを見ない。

### thinking の指定

Pi では起動時に run 全体・effort 別・ステップ別の thinking を指定できる。
番号付きステップなら `(thinking: high)` のように書く。値は `off`、`minimal`、`low`、
`medium`、`high`、`xhigh`、`max`。`basic`、`pro`、`ultra` は `(effort: …)` に書く。
起動時の直接指定は文書の metadata に優先する。計画には model と別に thinking の値、
出所、元の文言、適用範囲が出る。固定値の出所は台帳の `selection.thinking` に残る。

thinking 未指定時、実行時指定の model は親から継承し、環境設定の model は選ばれた候補の
thinking を使う。skill の `Pi thinking` 既定値は `basic`=`medium`、`pro`=`high`、
`ultra`=`xhigh` で、同じ行の skill model が選ばれた場合だけ適用する。セルが `-` なら親から
継承する。thinking 要求（`-` でない skill セルを含む）には `request.thinking` 対応の Pi と
explicit model channel が必要。古いホストや非対応の level は、黙って継承や値の丸めをせず
計画段階で停止する。Claude Code は Pi 列を使わず、Agent 呼出しで thinking を指定できない
ため、実行時の thinking 要求があれば承認前に `blocked` にする。

model 要求は、`--model` の値でも自由文でも、末尾に thinking を接尾辞として付けられる。最後の `:` の後ろの文字列が上の level のいずれか 1 つと完全に一致するとき（`gpt-6.2-sol:xhigh`）、コロンの前を model、その level を実行時の thinking 要求（照合種別 `exact`、適用範囲は model 要求のもの）と読む。それ以外の `:` は model 名の一部（`vendor:model-v2` のような id はそのまま一つの名前）。Claude Code では接尾辞付きの要求は実行時の thinking 要求に当たるので承認前に `blocked` になり、接尾辞の無い値は model 要求だけとなる。

`--auto` でも model と thinking の両方が exact match でなければ実行しない。起動時の
「深く考えて」などの自然言語や model の略称・別名・接頭辞・系列は、解決先と適用範囲を
明示承認する必要がある。headless なら開始前に `needs-human` で停止し、解決内容を見せる。

### ステップの agent を選ぶ

既定ではターンの子は run の既定 agent として動く: Pi では `general-purpose`、Claude Code では同梱の `orchestrator-turn`（下の「Claude Code: 既定の agent」を参照）。あるステップのターンを別の agent で走らせるには、ステップの最初の物理行に他の metadata と並べて `(agent: NAME)` を書くか、起動プロンプトで run 全体またはステップ単位に agent を名指しする。空の、または重複した `(agent: …)` は承認前に run を block し、異なる agent が要るステップは別のステップにする。agent は model や thinking とは別に選ばれる。

- **優先順位。** 起動プロンプトが名指しする agent、次にあなたが指定した入力文書の `(agent: NAME)`、最後に run の既定 agent。子の agent を選ぶ設定を公開するホストは無いので、その段は「absent」で、探しに行かない。`--agent` フラグは無い。
- **承認前に確かめる。** run の既定 agent が `general-purpose` でないとき（Claude Code の run はすべて）のその既定 agent と、ターンが名指しするそれ以外の各 agent について、plan を示す前（`--auto` では何かを委譲する前）に、スキルがその存在を確かめて定義を記録する。agent と scope の組ごとに 1 回。
  - Pi では、ホストの `delegation_contract` の `resolve` に agent を `agentScope: both` で問い合わせる。project の agent を使うのは、ホストが workspace を trusted と判断するときだけで、そうでなければホストは user の agent に落とし、plan はそれを `Warnings:` に書く。ホストは agent の出所（`user`、`project`、組み込みの `general-purpose`）、定義ファイル、`tools:` と `disallowedTools`、宣言された `model:`、trust の状態を返す。これより前のホストのビルド（pi-extensions の変更 `c87db96` より前）はどれも返さない: agent は存在するがツールが不明で、表がそれを警告する。
  - Claude Code では、セッションの system メッセージが持つ agent 一覧（`<type>: <description> (Tools: …)`）をスキルが読む。一覧が示すのは type のツールだけで、定義の他のことは示さない。
- **表が示すもの。** `Agent` 列は agent とその scope を示す。`Agents:` 行は agent ごとに、定義の出所とファイル、`tools`、`disallowedTools`、宣言された `model:` と、警告（ツール不明、書込ツールも shell も無い、宣言 model がそのターンの解決済み model ではない）を示す。Claude Code で分かるのはツールだけ。
- **承認を止めるもの。** 見つからない agent、分かっているツールに書込ツールも shell も無い agent（ターンの deliverable を書けない）、そして Claude Code では、記録が `Agent` を外していると示さない agent（subagent を起動できる。組み込みの `general-purpose` がそれに当たる）。plan は理由とともに示され、承認は求めない。別の agent か既定にするかを答えると、変更後の plan が新しい run ディレクトリに書かれて再び示される。`dispatch-check` もそれらのターンを拒否する。ツールが不明な agent、または宣言 model が解決済み model と違う agent は、あなたが量る警告であり、承認は止めない。
- **model は plan のもののまま。** 呼出しは plan が承認した model を運ぶ。どちらの harness も、agent 自身の `model:` でそれを置き換えることはしない。宣言 model を示すのは食い違いが見えるようにするためで、適用するためではない。
- **`--auto` では。** 表を示さないので、スキル自身が `plan-table --auto` を走らせる（作り直した plan が `--auto` で進むときも同じ）。agent が見つからない、deliverable を書けない、Claude Code で subagent を起動できる、またはターンの model と違う model を宣言しているとき、helper は exit 1 を返し、run は委譲の前に `needs-human` で止まる。
- **挿入されるターン。** リカバリの `debug` ターンと decision ターンは、直前のターンがどの agent で動いていたかに関わらず run の既定 agent で動く。再 execute ターンと decision の再実行は、やり直すターンの agent と scope を引き継ぐ。restart judge は専用のテンプレートのままで、run の既定 agent で動く。judge の agent を検査するコードは無い。
- **Claude Code: 既定の agent。** スキルは `subagents/orchestrator-turn.md` を同梱する。これは subagent が得るツールのうち `Agent` だけを除いてすべて継承するので、ターンは `Agent` ツールで subagent を起動できない。run はこれを契約 record の `default_agent` に記録する。agent 一覧に載るのは、あなたが user の agents ディレクトリへリンクし、新しい Claude Code プロセスを起動した後だけである（定義は動いているプロセスには再読込されない）: `ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-turn.md" "$HOME/.claude/agents/orchestrator-turn.md"`。無ければ plan は承認できず、スキルはそう伝える。Claude Code で別の agent を名指しするステップには、`Agent` を外した定義（`disallowedTools: Agent`、または `Agent` を含まない `tools:` リスト）が要る。組み込みの `general-purpose` はそこでは名指しできない。
- **Claude Code: 塞がれていないもの。** Skill ツールはターンに意図して残してあるので、ターンは frontmatter が `context: fork` のスキルを呼べる。それが起動する subagent は、スキルが agent を指定しない限り `general-purpose` で、`Agent` を持つ。これは受け入れたリスクで、実測はしていない。ターンがシェルから動かす `claude -p`、`SendMessage`、agent を起動する MCP ツールも同様に対象外。agent 一覧が既定 agent の `disallowedTools` を除外として示すかは実測していない: 示さなければ既定 agent は拒否され、run は始まらない。
- **step-design 用の agent（両方の harness）。** スキルは 2 つ目の agent `subagents/orchestrator-step-design.md`（ツールは `Read`・`Grep`・`Glob`）を同梱し、step-design 子（「ステップの決め方」を参照）をそれで動かす。それぞれの harness の user の agents ディレクトリにリンクする。Claude Code では既定の agent と同じく: `ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.claude/agents/orchestrator-step-design.md"`。Pi は user 階層の agent を、自分の agent ディレクトリ（既定は `~/.pi/agent`。`PI_CODING_AGENT_DIR` または `--agent-dir` で動く）の `agents/` から読む: `ln -s "$HOME/.pi/agent/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.pi/agent/agents/orchestrator-step-design.md"`。agent ディレクトリを動かしたときは、どちらのパスもそこから始まる。起動ごとに、子を最初に起動する前に 1 回確かめ（リストをそのまま使う run では確かめない）、`agent` 記録は書かない（台帳はこの子を持たない）。Claude Code では一覧のその行が `(Tools: Read, Grep, Glob)` を示すこと、Pi ではホストの `resolve` を user の scope（子の起動が持つ scope）で問い合わせて、ちょうどそのツールが返ること（`Glob` は `find` と読む）。行が無い、`Unknown agent`、または他のツールであれば、承認の前に run は `blocked` で止まり、agent が無いときはスキルがその harness のリンクのコマンドを示す。
- **制限付き metadata。** `(agent: …)` は `(model: …)`、`(thinking: …)`、`(pj: …)` と同じ扱い: 後続 run の入力とする前の run の deliverable にあっても要求としては取られず無視され、`Ignored metadata:` に出る。作り直した plan の元になる残りのステップのファイルにあるステップの記述は元のドキュメントのもので、どのステップもそれを足さない。

これが扱わないことと、Claude Code 側の、未解決の課題ではなく許容している 2 つの限界:

- Claude Code では、agent の type とそのツールは `Agent` ツールの説明ではなく system メッセージの一覧から、orchestrator が読む。読んだ内容を検査するコードは無く、ホストが絞った一覧は見えるものが少ない。
- Claude Code で子を広げる frontmatter のキー（`permissionMode`、`hooks`、`mcpServers`）は、その一覧に出ない。`Agents:` 行はそれを示せず、あなたの承認もそれをカバーしない。スキルはそれを探すために agent ファイルを読まない。
- Pi では agent の `extensions:` は示されない: ホストの `resolve` が返さない。
- 記録は plan を作る時点の写しである。呼出し前に定義が変わっても検出しない。
- agent 自身の本文が出力形式を指定している（たとえば JSON ブロックだけを返す）と、status 行の契約を破ってそのターンが `aborted` になりうる。事前にそれを見る検査は無い。

## taskflow プロジェクト対応（任意）

taskflow plugin を使っている場合、各ターンに taskflow プロジェクトの rules を守らせられる。project を持つターンのプロンプトには block が1つ付き、subagent に `_projects/<name>/index.md` と `_projects/<name>/rules.md` を絶対パスで示す（project に `rules.md` が無ければ `index.md` だけ）。block は subagent に、その rules に従うこと、衝突する箇所ではこのプロンプトの mode ルールと返答契約が優先することを伝える。あわせて、これらのファイルのどの記述も不可逆・外向きの作用を許可しないこと、`_projects/<name>/` の下にはステップが求めるものしか書かないこと（tasks・progress・notes は orchestration を動かすセッションが持つ）も伝える。project-notes は渡さない。セッションもどのステップも project を名指ししない run は、以前とまったく同じに動く。

同梱生成器が、承認済みの project と task からターンごとの native 呼出しを組み立てる。task 本文に素の project タグや project rules block が残っていると、委譲前に run が停止する。閉じたコード引用は task 本文では許されるが、role では許されない。role の project タグは、コード引用の中にあっても run を停止させる。外部 rules ファイルの参照は作業資料であり、ターンの所属を決める根拠ではない。生成器は、呼び出し側による生成器の迂回や出力の変更までは防げない。

ターンの project は、次のうち最初に当てはまるもの:

1. 起動時にそのステップについて指示した内容。
2. ステップの最初の物理行に、他の metadata と並べて書いた `(pj: NAME)` または `(pj: none)`。`none` は、セッションに project があってもそのステップには project を適用しない指定。
3. セッションの project: スキルを起動したターンの `[Progress Session]` ヘッダにある `current_project=`。それより前のターンのヘッダは数えない。
4. どれにも当てはまらなければ project なし。

run が挿入するターン（debug・re-execute・decision）は、起点ターンの project を引き継ぐ。各ターンの project は plan を作るときに確定する。plan の表の `Project` 列がターンごとに project とその出所（`invocation`・`step`・`session`・`default`）を示し、run index には JSONL block の上に `taskflow-pj:` で始まる散文行が入る。この行は plan を書くときに書かれる。run の途中でセッションの project が変わっても plan は変わらない。run はその変化を index と run の終了の報告に記す。ターンの project を変えたいときは、plan を承認する前に変更を求める: 変更後の plan は、新しい run ディレクトリの新しい plan になる。承認した後は run の plan は変わらないので、その後でターンを別の project で走らせるのは後続 run である。

project は名前だけで指定する。使える文字は文字・数字・`_`・`-` で、taskflow の `pj:` と同じ。パスや別の workspace の project は受け付けない。project は、セッションを起動したディレクトリから求めた taskflow の root（そのディレクトリ自身か祖先のうち、`_projects/_state` を持つ最も近いもの）の下にある必要がある。

taskflow も起動時のプロンプトを読むので、そこでの書き方には注意が要る:

- 素の `pj:none` を書くと、taskflow がセッションの project を外す。run にはセッションの project が無くなり、project を名指ししたステップだけが project を持つ。
- 素の `pj:foo` を書くと、taskflow がセッションを `foo` に切り替える。自分の値を持たないターンはすべて `foo` になる。
- セッションに触れずに1つのステップへ project を指定するには、`(pj: foo)` か、バッククォートで囲んだ `` `pj:foo` `` と書く。taskflow はどちらも無視する。

project を解決できないとき — セッションのディレクトリかその祖先に taskflow の root が無い、名前に他の文字が入っている、`_projects/<name>/index.md` が無い — は、plan 承認の前に理由を示して run を `blocked` で止める。あなたが名指しした project でも、セッション由来の project でも同じで、project なしで続けることはしない。空の、または重複した `(pj: …)` は他の metadata と同じく block する。解決には `node` で `scripts/taskflow_pj.js` を実行する。

project の rules は、block を通じて各ターンの作業（deliverable を含む）に届く。run 自身が run ディレクトリに書く記録（`index.md`、証跡ファイル、判断の依頼へのあなたの回答を書き写したファイル）には届かない。書くものに何か（行・語・見出し・キー）を足せという rule はそれらの記録には当てず、記録はスキル自身の書式のまま書かれ、run は免除も求めない。書いてよい内容を制限する rule は外さない。記録に必要な内容をその rule が禁じるときは、run は `needs-human` で止まり、その rule と記録を示す。

### 文書を渡さずにセッションのタスクを実行する

入力文書を渡さず、作業を述べる文も書かずに起動し、起動したターンの `[Progress Session]` ヘッダに空でない `current_project=` があるとき、run はこのセッションが着手しているタスクの `## Next Steps` 節を todolist にする。作業を述べる文はその起動自身の todolist で（リスト行が無ければ 1 ステップ）、タスクの Next Steps は使わない。フラグだけでは作業を述べたことにならず、タスクのステップを指すだけの文や絞るだけの文（「次のステップをやって」「テストだけ」）も同じで、絞る文は項目を絞る。ヘッダが無ければ、指示を持たない起動は Step 0 ゲートでリジェクトされる。

- **どのタスクか。** project の 3 つの状態フォルダにあるタスクファイルのうち、このセッションの id でタグ付けした行（`[s:<sid>]`。`sid=` はヘッダの値）のうち最も新しいものを `@log` に持つファイル。時刻は実時刻として比べるので、オフセットの違う行どうしも正しく比べられる。`1_in_progress` だけを見てタスクを選ぶことはしない。
- **止まるとき。** そうした行を持つタスクファイルが無い（着手した直後のタスクにはまだ無いことがある）、最も新しい時刻を 2 つのタスクファイルが共有する（同じラウンドで更新した 2 つのタスクは同じ時刻になる）、最も新しいものが `1_in_progress` に無い（`0_todo` や `2_done` にあるより新しい紐づきを飛ばして、古い着手中のタスクに落ちることはしない）、または run が選んだタスクファイルに `## Next Steps` 節が無い。run は理由を引用して止まる。箇条書きが 1 つも無い節は、Step 0 ゲートと同じくリジェクトされる。
- **ステップ。** 節のトップレベルの箇条書き 1 つがリストの 1 項目で、字下げした行はその項目に含まれる。ドキュメントのときと同じく、そのリストがそのままステップになる。`--plan` なら、そのリストがステップであるか（境界ごとに理由を付けて）、そこから `steps.md` を書くかを、ドキュメントのときと同じく step-design 子が決める。タスクファイルが run の入力文書になり、各ターンはそのパスを受け取る。ステップの metadata の規則はそのまま当てはまる。run ディレクトリの slug は、タスクファイル名から先頭の日付を外したもの。
- **実行済みのとき。** plan の表の `Source:` 行が、タスクファイルと、その最も新しい紐づきの時刻、同じ Next Steps を実行した過去の run を示す（そのため run は `--next-steps` の出力を run ディレクトリに `next-steps.json` として保存する）。同じタスクファイルの同じ Next Steps（sha256 が同じ）を記録した run index がすでにあれば、plan はそのことと、その run の名前を示す。`--auto` ではそこで `needs-human` として止まる（警告を見る人がいないため）。それ以外では `--auto` は通常どおり効く。run がこの記録（JSONL block の上の `taskflow-task:` 散文行）を書くのは plan が承認されてからなので、提示された plan で止めた run は数えない。タスクファイルを文書として渡して始めた run も数えない。`Source:` が示す過去の run は `Same todolist:` にも出る。ただし source 表（`<plan id>-task-sources.json`）を持たない古い run は除く。
- タスクを探すには `node` で `scripts/taskflow_pj.js --next-steps` を実行する。タスクファイルへの書き込み（本文、`@log`、`## Next Steps`）についてスキル自身は何も定めない。セッションがそこに何を記録するかは、あなたの taskflow の規則とセッションが持つ文脈に従い、スキルが無いときと同じである。ターンにはその規則は届かず、ターンの prompt が述べるのは、project のタスク・進捗・ノートはセッションが持つ、ということだけ。
- 後続 run は、タスクの Next Steps を自動では todolist にしない。使うにはタスクファイルを名指しする（「run の終了後 — 後続 run」を参照）。

## Failure リカバリループ

`execute` ターンが planned check（例: テスト）を走らせて失敗し、その失敗がリポジトリ内で修正可能に見える場合、status `failed` を返し **Failure report**（Error / Reproduction / Error output / Target file(s) / Context）を書く。オーケストレータは次に:

1. `debug` ターンを挿入 — 根本原因を診断し最小 diff を提案する（diff の適用は自身では行わない）、
2. re-execute ターンを挿入 — その diff を適用し check を再実行する、
3. 通れば本流に復帰、通らなければもう1サイクル回す。

ターンごとの**サイクル上限**はデフォルト 2（workflow spec で上書き可）。上限に達してもなお失敗している場合は `blocked` に格上げして run を停止する。`debug` ターンが `needs-human`（例: 修正がタスクの許可範囲外）を返した場合も run を停止する。

### リカバリループに入らないもの

診断する価値があるのは `failed`（作業は走った・check が通らなかった・ここで直せそう）だけ。次の4つは意図的にループを迂回する:

- **`blocked`** — Pi の CLI 経路では、プロンプトファイルの書込失敗・読込失敗・空内容も CLI 起動前に停止する。再試行せず、abort の再投入ゲートにもリカバリにも入れない。run index にはパスと診断を記録し、実行されていない委譲の attempt は作らない。ツール呼び出しが**権限システムに拒否**されたターンも含む。拒否はリポジトリ内のバグではないので、再実行しても毎サイクル同じ壁に当たる。run を止めて利用者に尋ねる。ターン自身がこれを免除することはできない — 拒否された呼び出しを「不可欠でない」と判断し、それ無しでタスクを完了できた場合でも、status は `ok` ではなく必ず `blocked` になる。拒否された呼び出しの効果を別の手段で再現してもならない（拒否された `git stash` の代わりに `cp` や編集でファイルを戻すなど）。別の、より安全な操作は再現に当たらない。Claude Code ではこれを機械検査も行う: 各ターンの status 行を読んだ後に `scripts/deny_scan.sh` がターンと、そのターンが起動した agent の transcript を走査し、検出された拒否は自己申告の `ok` を上書きする（orchestrator 自身が停止したターンでは、代わりに `needs-human` になる: 停止が拒否に見える痕跡を残すことがあるため）。検査は拒否された呼び出しをすべて数える — 権限ルール、plugin の hook、auto mode classifier（到達できなかった場合を含む）、承認されなかった許可確認、中断された呼び出し。判定結果は run ディレクトリに試行ごとのファイルとして残る（ターン `05` の 1 回目の試行なら `05-1-deny.txt`）。
- **`needs-human`** — 利用者にしか提供できない具体的な情報・判断・操作が必要なターン。
  返答には `Reason: <specific observed blocker>` と
  `Human request: <exact question to answer or action to take>` を最終 status 行の前に含め、
  理由や依頼を知るために成果物を読ませない。単に複雑・未完了というだけでは利用者への依頼にならない。
- **`needs-decision`** — 失敗ではなく分岐に当たったターン。後述の decision ループへ回る。
- **`aborted`** — タスクについて**何も報告していない**ターン。返答に所定の status 行が無い（中断・kill・契約逸脱）場合、**形式は正しい status 行が最終行以外に置かれている**場合（アンカーは位置であり、位置を外して読むと途中で切れた返答が完了扱いで通ってしまう）、そしてそもそも返答が来ず**ターン watchdog**（後述）が打ち切った場合の両方を含む。診断すべき失敗が存在しないので、orchestrator は診断しない。そのターンは**最大1回だけ**、**再投入ゲート**を通ったときに限って再実行する: 停止が確認され、拒否検査（Claude Code）が clean で、判定役（`ultra` の固定の委譲で、ターンではない）が、その試行の証拠から「ターンを最初からやり直しても、既に起きた作用を重複させない」と判断すること。そうでなければ、最初の abort で `needs-human` として run を停止する。再実行はサイクル上限を消費しない。Pi では停止を確認できないので、abort すれば必ず run が止まる。止まる前に、スクリプトが子のセッションからそのターンの最後の応答をそのまま `<deliverable 名>-last-reply.md` に写し（応答が無ければ `(no reply)`）、停止の報告は、そのファイルと状態を示す `child-record:` 行を載せる。ターンを自動でやり直すことはない。やり直したいときは follow-up run を頼む。

各ターンは返答の**最終行**を `status: <...>; file: <path>` に固定し、orchestrator はその行だけから結果を読む。だから status 行を欠いたターンは推測せず `aborted` として扱う — 沈黙した／壊れたターンが成功として通り抜けるのではなく、はっきり失敗する。

**`failed` を提示されるのは `execute` ターンだけ。** この status は「planned check が通らなかった」と定義されており、その check を走らせるのは `execute` ターンだから。他のモードには `ok` / `blocked` / `needs-human` / `needs-decision` を渡す。それでも他のターンが `failed` を返した場合は契約違反として扱い、リカバリループ（診断すべき Failure report が存在しない）には入れず `needs-human` で run を停止する。

**orchestrator が steer したターンは run を止める。** Pi では、orchestrator は実行中のターンに steer（ツール自身の文言: 次の区切りで止まり、進捗を報告せよ）を送れる。steer を受けたターンは、status 行が `ok` でも未完のことがあり、次のターンはその上に載ってしまう。そこで、ある試行に steer が受理されていた場合、orchestrator は子の申告をそのまま残し、その試行を `needs-human` として記録する（申告が `blocked` または `needs-human` ならそのまま）。steer の run と送信時刻を run index に書き、run を止める。あなたには、step を期限に収まる大きさに分けるか、ターンの deliverable に記録された進捗から続けることを承認するよう求め、その deliverable のパスを示す。続行を承認するのは、その deliverable を入力に取る後続 run である（「run の終了後 — 後続 run」を参照）。この規則は、orchestrator 自身が steer を記録したことに依る。ターンの返信契約は変わらず、台帳の検査は steer が送られたかどうかを見分けられない。終わりかけのターンに steer が届いた場合も止まる。未完の作業が先へ持ち越されるより、あなたが 1 回見るほうを選んでいる。Claude Code には steer が無いので、そちらは何も変わらない。

## Decision ループ

ステップに `auto-plan`・`auto-survey`・`auto-execute` を明示すると、そのモードが許す範囲の判断を子に委任する。計画承認は Task 行に書いた作業（先行設計に沿った実装を含む）だけを対象とし、モデルが追加した作業や範囲外の変更は承認しない。`--decider` は子が実際に返した分岐だけに効く。停止時はステップと理由を本文に示し、子が理由を返さなければ未報告と明記する。裁定が残りのステップを変えるなら、plan は作り直される（下の「plan の作り直し」を参照）。

ターンは失敗ではなく**分岐**で止まることもある — 自分では解決してはいけない曖昧さ、優劣の付かない2つのアーキテクチャ、推奨を1つに絞れないレビュー所見。その受け皿が無ければ、そうしたターンの出口は `needs-human` しかなく、run 全体が終わる。

このときターンは status `needs-decision` を返し、deliverable に **Decision request** を4フィールドで書く:

| フィールド | 内容 |
|---|---|
| Question | 何を決めるのか。分岐の各側がどこから来たかを名指す: ターンの `Task:` 行（step の文面そのもの）、`Part:` 行（分割された step のうちそのターンの担当分を orchestrator が書いた文）、入力のパス、または常設ルール。 |
| Options | 2つ以上、それぞれの trade-off 付き。 |
| Impact on remaining steps | `none`、または改訂後の残ステップ列。 |
| Work state | `complete`（deliverable は有効で、分岐の申告のみ）または `stopped`（決定なしでは完了できなかった）。 |

不備のある request は decision として扱わない — `needs-human` として読み、run を停止する。これは意図的で、この4フィールドこそが「本物の分岐」と「仕事の丸投げ」を分けている。

その先は `--decider` によって変わる:

- **`llm`** — 裁定用に `review-dev` ターンを1つ挿入する。フォークを申告したターンの deliverable（それが挿入された debug ターンならその deliverable）、plan があればそれ、**入力ドキュメント**（分岐を「何に向けて」決めるかは run の目的であり、それは入力ドキュメントにしか無い）、そして挿入の直前に helper（`remaining-steps`）が書く**残りステップのファイル**（現在の plan のうち済んでいないステップ。済んだかどうかは「run の終わり方」と同じ数え方で、分岐が出たステップは必ず載る。`<run dir>/<裁定ターンの key>-remaining.md`。plan に全ステップ共通のブロックがあればその後ろに、ステップを書かれたとおりに載せ、一部のターンが済んでいれば、残っている deliverable とそれを決めた記録を示す `Already done:` の行を続ける）を受け取り、ちょうど1つの選択肢を理由付きで記録する。request に列挙されていない選択肢を採ってもよい（その旨を明記する）。回答は答えるだけで、ステップは書かない。返答は、status 行の直前に orchestrator が読む次の1行で終える: `adjudication: work-state=<complete|stopped>; option=<listed|unlisted>; plan=<unchanged|changed>`。`plan=` はその回答が残りのステップを変えるかどうか。orchestrator はターンの deliverable を読まないので、この行が裁定を orchestrator に運ぶ。ただし不可逆・外向きの作用を伴う決定、run の目的自体を変える決定は**裁定してはならない** — それらは `needs-human` として利用者に戻る。
- **`human`（デフォルト）** — すべての分岐があなたに来る。モデルが書いた指示どうしの分岐も同じで、Question が各側の出所を名指すので、それを見ればどう食い違ったかが分かる。ターンは挿入しない: run はステップ境界で止まり、質問と deliverable のパスを提示する。あなたの回答が decision record に書かれ、run が続く。待ちの間に、回答でも作業の依頼でもない入力（質問や不満）が来たときは、orchestrator がそれに返事をして待ちを開いたままにする。選択肢のどれか 1 つ（列挙されたもの、またはあなたが述べたもの）を選んだと読めない返事は回答ではない: 選択肢をもう一度示し、待ちは開いたまま。非対話実行（`claude -p` など）では提示された分岐に回答する主体が居ないので run はそのまま終わる — request はディスク上に残るので、それを読んで再開できる。

回答が残りのステップを変えないとき、続行は2形態のいずれかで、`Work state` フィールドから読み取る（推測しない）: **`complete`** かつ列挙内の選択肢 → deliverable は有効なまま、decision evidence を後続ターンの inputs に追加する。**`stopped`** または列挙外の選択肢の採用 → フォークを申告したターンを再実行する。親は、decision turn が裁定したならそのターン、あなたが裁定したなら human decision record であり、いずれも raising turn の model routing を保持する。再実行には、フォークを申告した試行自身の記録からスクリプトが書く小さなファイルも渡る。中身はその最後の応答（一字一句そのまま）と、申告した Decision request（`<deliverable 名>-last-reply.md`）。Pi では呼び出しの `handoff` で、Claude Code ではプロンプトの段落として子に届く。orchestrator 自身はこのファイルを読まない。セッションがメモリ上にしかなかった Pi の子は記録を残さないので、その再実行にはファイルが渡らない。

挿入されたターンが裁定した場合、orchestrator は Work state と選択肢が列挙内かどうかを、そのターンの `adjudication:` 行から読む。あなたが裁定した場合は、request とあなたの回答から読む。挿入されたターンの `ok` の返答に、正しい形の `adjudication:` 行が status 行の直上に無いとき、run は `needs-human` で停止する。推測はしない。

**plan の作り直し。** 回答が残りのステップを変えるとき — 選んだ選択肢の Impact on remaining steps が `none` でない、分岐を申告したターンを延期または置き換える、plan が持たない自律 mode の作業を求める — 、または起動時に model の解決が変わってターンが `stale-plan` で残ったとき、run の plan は**作り直される**。変えるかどうかは、あなたの回答なら orchestrator が読み、decision ターンならその `plan=` が言う。run の中で plan を修正したり、ターンを付け替えたりはしない。

- 決定の記録を書き、回答がセッションに求めることを行った後で、orchestrator は `plan-change --file <run>/index.md --cause <key>` を走らせる。`<key>` は、人間の回答を写した decision record、decision ターン、`stale-plan` のターンのいずれかの key。これが run に印を付け（`plan-change.json`。以後この run では何も委譲しない）、まだ済んでいないステップを、上の残りステップのファイルと同じ形で（`<key>` のステップは必ず載る）、plan の順に `<key>-remaining.md` に書く。この run の台帳は印の後に追記も編集もされず、ターンを入れ替えることもしない。
- 次の plan は、新しい run ディレクトリに、最初の plan と同じ道（ステップ → ターン → 表）で作られる。index には `continues:` で印を付けた run を書く。入力文書は残りのステップのファイルで、orchestrator はこれを全文読む。回答の後は step-design 子を起動する。子は、決定（あなたの回答を写した記録、または decision ターンの deliverable）、分岐を申告したターンの deliverable、止まった run の入力文書を、あわせて読むファイルとして受け取り、回答が変えるものを変え、`stopped` のまま残った分岐を申告したターンの作業は回答が外さない限りステップとして残し、ステップを返答する。表は `Steps:` にそれを全文で示す。orchestrator は decision ターンの deliverable を読まない。`stale-plan` のターンの後ではステップは変わらないので、子は走らず、残りのステップのファイルのリストをそのまま使い、その全ステップ共通のブロックは、どのドキュメントのものとも同じく運ばれる（「ステップの決め方」を参照）。残りのステップのファイルのステップにある `(model: …)`、`(thinking: …)`、`(pj: …)`、`(agent: …)` は元のドキュメントのもので、どのステップもそれを足さない。step-design 子が書いたステップは `--auto` に乗るので、ステップが変わっても、そのことでは止まらない。
- `plan-change` は `auto=yes|no` を返す。`yes` なら、他の `--auto` の制限が止めない限り、新しい plan は承認なしで進んでよい（承認 `auto-invocation`）。`no` なら表を提示してあなたの承認を待つ（`user-plan`。承認が無ければ、`dispatch-check` が最初のターンを拒否する）。`stale-plan` が原因のときは常に `no`。数を使い切った後に承認しても、数は戻らない。

承認は 1 つの plan につき 1 回。挿入されたターン（リカバリ、decision）は plan の承認にそのまま乗り、追加の承認は要らない。挿入の数を縛るのは上限だけである。

ターンごとの **decision 上限**は 2 回の挿入（workflow spec で上書き可）。数えるのは**挿入されたターン**で、`--decider=llm` のフォークだけが対象になる — あなたが答えるフォークは何も挿入せず、上限も存在しない（同じターンが3つ目・4つ目のフォークを持ってきても、そのつど提示される）。上限の目的は無人の run が堂々巡りで裁定し続けるのを止めることであり、毎回あなたの回答を要する run はそもそも堂々巡りできない。ここに上限を置いても安全は増えず、正当な3つ目のフォークが「上限到達」で返ってくるだけになる。上限に達したら `blocked` ではなく `needs-human` で停止する — 2回裁定しても収束しないのは判断過負荷であり、欠けているのは能力ではなくあなたの判断だから。decision 上限とリカバリのサイクル上限は**別々に**数え、どちらも接尾辞列を所有する起点ターンが持つ。**その列に加わるターンは、再実行であれ挿入された debug ターンであれ挿入された decision ターンであれ、すべて起点の残量から使う**（自分用の上限を新たに持たない）。そうでないと、ターンを1つ挿入するだけで毎回新しい上限が湧いてしまう。3つ目の数え方として、承認なしで作り直された plan を、`--auto=N` が 1 回の起動の run をまたいで数える（上記）。これは前の2つとは別に数える。

フォークは**挿入されたターン**が申告することもある（例: debug ターンが修正案を複数見つけた場合）。そのとき続行形態が (b) なら、再実行されるのはフォークを申告したターン（= debug ターン）であって元のターンではない。そしてその再実行はリカバリのサイクルを消費しない — リカバリ上限が数えるのは failed のサイクルであり、フォークは失敗ではないから。この往復が消費するものがあるとすれば decision の挿入1回だけで、それは `--decider=llm` のときに限られる。

`--auto` は `--decider=human` を上書き**しない**。`--auto` が飛ばすのは plan の承認だけで、human 裁定の run は分岐で待つ。

提示された分岐への回答は、残りのステップを変えない限り同じ run を続け、セッションは続ける前に、その回答が自分に求めることを自分の文脈で行う — decision record はそれを先送りしない。run の後の新しい自律 mode の作業の依頼は分岐への回答ではなく、後続 run である（「run の終了後 — 後続 run」を参照）。

権限拒否は decision ではない。拒否されたターンが `needs-decision` を報告した場合、`ok` の誤報告を捕まえるのと同じ機械検査で `blocked` に是正される — さもないと壁が decision 1回分を消費するか、最悪の場合は裁定で壁を迂回されてしまう。

## ターン watchdog

status 行が分類できるのは**返答してきたターンだけ**。subagent は返答自体をやめることもある — kill・中断・単なるハング — この場合は通知すら来ない。orchestrator はそれを自力で気づけない: 何かに起こされたときにしか動かないので、来ない返答を待つことは終わらない待機になる。

そこで各ターンは、背景で走る **watchdog**（`scripts/watchdog.sh`）と一緒に起動する。watchdog が orchestrator を起こすのは異常が起きたときだけで、次のうち早い方を報告して終了し、**その終了自体が orchestrator を起こす**。watchdog が起動できない（コマンドが拒否される、またはすぐ終了する）場合、orchestrator はそのターンをただちに停止し、run を `blocked` で終える: 時間の上限が無いターンを走らせたままにはしない。起床は次の 2 つ:

- **ウォールクロック期限**を超過 — `TIMEOUT`;
- subagent の transcript が停滞閾値のあいだ**伸びなくなる** — `STALL`。

正常系はこのどちらでもない。完了したターンは自身の完了通知を送り、orchestrator はその時点で watchdog タスクを停止する。watchdog は成果物が現れても**意図的に exit しない**: subagent はファイルを書いてから返答を作文するので、そこで抜けるとターン自身の通知より先に orchestrator を起こしてしまい、しかも返答作文の末尾区間が完全に無時限になる——watchdog が防ぐために存在している「検出されない待機」そのもの。ファイルは引き続き監視しており、`TIMEOUT` と `STALL` のどちらのメッセージも成果物が書かれていたかどうかを述べる。末尾ハングが読み取れるのはこのおかげ: 成果物はあるのに transcript が静止した、という形で現れる。

このメッセージにおいて「そのターンの実行中に書かれた」は効いている条件。監視する path に既にあるファイルは、そのままではこのターンの出力に見えてしまう（再実行は自分の path `<turn key>-<mode>-attempt<n>.md` に書くが、この検査はそれに頼らない）。そこで watchdog は、自身の起動時刻より新しい成果物だけを数える。古いものは stale として trace に1回だけ記録し、そのターンの出力としては決して報告しない。

watchdog は報告するだけで、自分では何も停止しない。`TIMEOUT` / `STALL` を受けると orchestrator はまず、形式の正しい返答が既に手元にあるかを確かめる（あればその返答でターンを分類する）。無ければターンを停止し、停止を最大 60 秒観測して `aborted` に分類する。再実行は再投入ゲートが許したときだけ（上の `aborted` を参照）— 読めない返答とまったく同じ扱い。失敗の診断はしない。何も報告しなかったターンには診断する材料が無いため。

既定値はスクリプト冒頭にある。変更はそこで行う:

| 設定 | 既定値 |
|---|---|
| 停滞閾値 | 600s |
| 期限なしで起動したターンの期限 | 3300s |
| ポーリング間隔 | 15s |

各ターンの期限は、承認された計画が示す値。ターンが行う処理の中身から決め、過去の実行時間は根拠にせず、3300 秒を超えない。orchestrator がこの値を watchdog に渡すので、既定値が効くのは期限なしで起動したターンだけ。長いツール呼び出しは外から見るとハングと区別がつかない（どちらも transcript は静止する）ので、停滞閾値のあいだ transcript を静止させる呼び出しは停滞として扱われる。どの検査が発火したかは run index に記録される。再実行は判定役の `ALLOW` 行の秒数で動き、その秒数は中断した試行自身の期限と同じ。期限に達した試行は再実行しない。判定役は出されず、run の報告がそのステップをより細かく分けることを勧める（各ステップが期限に収まるように）。

watchdog が縛るのは時間であって正しさではない。「ターンが長すぎた」ことは言えるが、「ターンが間違ったことをした」ことは言えない。

## run の終わり方

plan に足されるターンは無く、終了時の検査も無い。plan の最後のターン（または最後の親の step）が分類され、止まり・待ち・plan の作り直しがどれも開いていなければ、run はそこで終わる。それ以降、未完の作業を探すターンは走らない。`needs-human` や `blocked` で止まった run は終わっていない。

orchestrator は `end-report --file <run>/index.md` を走らせ、出力をそのまま貼る。出力は、plan の各項目のターンごとに 1 行の表（項目、ステップ、ターン、結果を決める記録、その状態、deliverable。interactive の項目は `not run`）と、`OK end-report state=<ended|stopped> items=<n> done=<m>` の行である。ステップが済んだとは、最後の記録が最後の試行が `ok` で終わったターン、またはあなたの decision record であることをいう。`state=ended` はすべてのステップが済み、plan の作り直しの印も無いことで、これだけが run を終わらせる（後続 run と worktree の削除はこれを見る）。`stopped` でも終了コードは 0 だが、run は終わっていない。

終わりの報告には、表のほかに、orchestrator 自身がこの run で行ったことと、run が持つ worktree の扱いを書く。残りの作業の一覧や、これからの作業の案は載せない。作業をさらに頼むなら、それは後続 run である。終わりに orchestrator がターンの deliverable を読むのは、セッション自身の文脈が求める記録（taskflow の規則など）へ値を写すときだけで、run の進め方を決めるためには読まない。

古い build が書いた run は、`kind: close` のターンや amendment の記録を持つことがある。それらは `validate` と `audit` で読めるが、`dispatch-check` は close のターンを拒否し、`end-report` は数えない。

これは一部、プロンプト層だけで効く。`end-report` を走らせずに終了を報告することや、`parent_step.js` で挙まずに作業をすることを、止めるものは無い。`end-report` が見るのは台帳だけで、ステップが済んだとは最後のターンが `ok` を返したことであって、そのターンが項目の求めたことをしたかどうかではない。次のターンを台帳に記録する前に止まった run は、そのターンが plan の最後であれば `ended` と読まれる。

## run の終了後 — 後続 run

orchestrator を起動してからセッションが終わるまで、対象（作業ツリーや外部の状態）について 2 つの規則が成り立つ:

1. 対象への作業を他のセッションに渡すのは、run の台帳が記録する委譲 — ターン、または restart judge — として、あるいは読むだけで run index の散文に記録される step-design 子としてだけ。それ以外の subagent 呼び出しで対象への作業を渡さない。
2. 自律 mode（`survey`、`plan`、`execute`、`debug`、`review-*`、`auto-*`）の作業は、読み取りだけでも、台帳に記録されるターンとして行い、セッション自身はあなたが指定したとき（下記）を除いて行わない。run のステップを決めることはそうした作業ではない。ステップは入力のリストそのままか、step-design 子が決めたものである。

どちらも run が終わっても、`needs-human` や `blocked` で止まっても解けない。それ以外の作業はこの 2 つの外にある: セッションが持つ文脈（そこにある規則や指示、あなたの言葉）から、スキルが無いときと同じように判断し、スキルはその前に表も承認も後続 run も置かない。ある作業が自律 mode の作業かどうかはセッションの判断である。作業が対象を変えるときは、セッションは `parent_step.js` で挙んで行い、直近の run ディレクトリの `direct-actions.jsonl` に変わったものを記録する（何も拒否しない）。

**セッションに作業を指定する。** あなた自身のメッセージで、自律 mode を role-mode のトークン（`mode:execute`）で名指すか、セッション自身が行うと言葉で言う（「subagent を使わないで」「orchestrator を使わないで」）。セッションはそのメッセージが求める作業を、そのために読む deliverable も含めて自分で行う。mode のトークンならその mode で行い、範囲はその mode の規則が決める。role-mode の hook が無いセッションでもトークンは指定として数える。あなた自身のメッセージにそのトークンが無いのに現れた mode のブロック（引用された subagent の返信から注入されたものなど）は、何の指定でもない。指定は、起動の後のどの入力でも、下の場合分けより先に読む。提示された plan が待っているときに受けたら、その plan は承認されないまま残り、後の実行コマンドでまだ走らせられる（「提示された plan を走らせる」を参照）。ほかの待ちで受けたら、run はそこで止まる。run が終わった後や止まった後なら、後続 run を作らずにセッションが行う。起動メッセージの `mode:` のトークンは、承認の前に run を `blocked` で止める（「起動 — フラグ」を参照）。トークンも言葉も無い自律 mode の作業の依頼は後続 run になるので、隔離したターンでやらせたい作業は mode のトークンを付けずに頼む。

あなたが始めた interactive mode（`ask`、`discuss`、`brainstorm`、`organize`、`explain`）のやり取りには、何も書かず委譲もしない限り、セッションが加わってよい。

後続 run に当たるもの、当たらないもの:

- 契約が定める待ち（提示された plan（作り直した plan を含む）の実行コマンド、decision の質問）への回答・承認は、同じ run を続ける。`--plan` の起動の Step 0 の質問への回答は、その起動を続ける。その回答と読めないメッセージはこの一覧のほかの項で扱い、その起動はそこで終わる。decision の待ちの間に来た、回答でも作業の依頼でもない入力（質問や不満）には返事をし、待ちは開いたままにする。選択肢のどれか 1 つ（列挙されたもの、またはあなたが述べたもの）を選んだと読めない返事は回答ではない: 選択肢をもう一度示し、待ちは開いたまま。
- それ以外で、指定の無い自律 mode の作業を求める入力は後続 run であり、前の run の plan を変えない。`needs-human` や `blocked` で止まった run は、台帳に未実行ターンが残っていても続けない。
- 指す先が明確でない入力（「次ステップ」「進めろ」）は、待ちが開いていなければ「この run に残りステップはない」と答え、後続 run として扱う。その todolist は下の場合のうち最初に当てはまるものから取り、どれも当てはまらなければ todolist か `--workflow` を求める。タスクの `## Next Steps` がその指す先になることはない。
- 提示された interactive 項目への回答は次の plan の入力であり、実行の指示ではない。
- steer でターンが止まった後の「deliverable の進捗から続行してよい」は、その deliverable を入力に取る後続 run である。
- 自分の起動プロンプトを付けて orchestrator をもう一度起動する入力、および run ディレクトリを残さずに止まった後の入力（上の `--plan` の質問への回答を除く）は、後続 run ではなく起動である: Step -1 以降がそのまま適用され、その起動自身の flag が効き、何も引き継がれず、`continues:` の行も書かない。上の 2 つの規則は、そのまま効く。

後続 run は:

- 新しい run ディレクトリと新しい plan `r0` を持ち、前の run の台帳には何も追記しない。index に `continues: <前の run ディレクトリ>` の行を書き、この行が 2 つの run をつなぐ唯一の記録になる。前の run の deliverable はパスで渡す。
- Step -1 の判定をやり直さない: harness、depth、child check の `scope`、workspace、helper のパスを再利用し、自分の index にも記録する。経路の利用可否はこの run のためにもう 1 回読み、model は解決し直す。
- セッションの project は、後続の入力を運ぶターンの `[Progress Session]` ヘッダから取る。前の run からは何も引き継がない。
- `--workflow`、`--decider`、`--roles`、元の起動プロンプトの model 要求・thinking 要求・agent 要求（model は `--model` と自由文の両方）を引き継ぐ。後続の入力に model・thinking・agent の指定があれば、その run ではそちらで置き換える。`selection.scope_ref` は、引き継いだ要求を `carried:<元の scope_ref>`、後続自身の要求を `followup:<scope>` と書く。表には元の文言が出る。agent 要求は `selection` に載らないので `scope_ref` を持たない。`--model` flag と自由文の model 指定が両方あれば不正とする規則は 1 つの起動プロンプトの中だけのもので、引き継いだ要求と後続の要求の間には当てない。
- `--auto` を引き継がない: 表は必ず提示し、あなたの明示的な承認を要する。残りのステップが変わって作り直された plan は後続 run ではない（「Decision ループ」を参照）。

todolist は、次のうち最初に当てはまるものから取る:

1. **あなたが todolist を渡した**（文書、タスクファイルの名指し、または作業を述べた本文 — リスト行がまったく無ければ、あなたの言葉のままの 1 ステップで、`input-todolist.md` に変えずに保存する。「進めろ」「実装しろ」「03-plan.md の手順をやれ」のように、作業を述べずに以前の作業を指すだけの文面はこれに当たらない）: 起動と同じ扱いで、Step 0 ゲートも通す。
2. **前の run の deliverable に番号付きのステップ一覧がある。** あなたが名指しした deliverable、なければ前の run で最後に `ok` で終わった `plan` ターンの deliverable が、入力文書になる。orchestrator は候補を、番号付き一覧の有無とどの見出しの下かを見るためだけに読み、指定する 1 つを入力文書として全文読む。一覧の数え方はどの文書とも同じ: code fence の外で、字下げのない `1.` または `1)` で始まる行が項目の頭で、範囲は同じか上位の見出しまで。その文書にある `(model: …)`、`(thinking: …)`、`(pj: …)`、`(agent: …)`、auto-* の mode は要求としては取らず、表の `Ignored metadata:` 行に出る。リストは、`--plan` なしの起動と同じく、そのままステップとして使う。表が示された後に別のステップを言葉で求めれば、step-design 子が決める。
3. **どの入力にもステップ一覧が無い。** あなたが作業（「進めろ」「実装しろ」）またはステップ表を求めたときで、かつ workflow spec が有効なときだけ、step-design 子が spec の推奨列の上にステップを組む。`request.md` として run ディレクトリに変えず保存したあなたの依頼が、子のドキュメントになる。ステップは前の run が済ませた行より後の行を受ける（その行を名指すファイルを orchestrator が子に渡す。前の run の項目が `(workflow-step: ID)` を持っていればその記述から済ませた行がわかり、そうでなければ orchestrator が判断し、そう述べたうえで `Warnings:` に示す）。各ステップに `(workflow-step: <id>)` を付け、前の deliverable は各ターンにパスで渡す。子は前の run の deliverable を読まず、この組み方については spec 自身の案内に従う（`dev` は実装を 1 ステップのままにし、`research` は表を行ごとにたどるのではなくそのラウンドに従う）。spec の Defect-fix の文面を写すのは、あなたの依頼が欠陥修正だと述べているときだけで、そうでなければ写さず、`Warnings:` に欠陥修正なら足すよう出す。このステップは、あなたが表を承認した時点であなたの作業として扱われる。有効な spec が無ければ何も組まず、todolist か `--workflow` を求める。設計の中身に沿ったステップが要るときは、その設計は、ステップ一覧を持つならドキュメントになり（場合 2）、workflow の上に組むステップなら step-design 子があわせて読むファイルになる。

どの場合も、表を提示して実行コマンドを待つ。step-design 子を除いて、それまでに委譲されるものは無い。

plan の提示と停止報告は、plan の外の作業を約束しない。interactive 項目は項目として列挙するだけで、回答後に新しいステップ表を示す、とだけ書く。停止報告は理由と、あなたに求める入力で閉じ、固定の締めの文は無い。run の終了の報告は「run の終わり方」にある。

これはプロンプト層だけで効く。ホストも run の状態も、セッション自身の編集や委譲を拒否せず、`parent_step.js` が記録するのは、それが挙んだものだけである。この規則が答える逸脱 — run が止まった後に親が対象を自分で編集し、手書きの委譲を送った — は、1 つの親 model のもとの Pi セッション 2 件で観測された。他の model での率は不明。ある作業が自律 mode の作業か、あなたの言葉がそれを指定しているかは、セッションの判断である。

## Workflow spec

workflow spec はタスク種別のガイダンスを供給する。推奨列の columns は安定した
`id`、`mode`、`effort`、`task` であり、これに failure-policy cap が加わる。effort cell は
`(infer)` または `basic`、`pro`、`ultra` のいずれかで、model を名指しせず、mode に対する
一般的な effort default も定めない。

pin が適用されるのは、番号付き todolist ステップが明示的に `(workflow-step: ID)` を持つ場合だけ。
bound `(infer)` 行も最終 instruction の分類を使う。この metadata が無ければ全 workflow 行は
ガイダンスまたは警告に留まり、ターンは自身の model または effort metadata が勝たない限り
inferred effort を使う。明示 model と effort は常に binding より優先する。

本スキルは spec を 2 つ同梱する。`--workflow=<name>` または todolist 内での名指しで有効化する。別のタスク種別の spec を追加するには `WORKFLOW_SPEC_AUTHORING.md` を参照。どの入力にもステップ一覧が無い後続 run も、step-design 子が有効な spec の列の上にステップを組む（「run の終了後 — 後続 run」を参照）。

- **`dev`**（`workflows/dev.md`）: 開発／実装作業向け（調査 → 設計 → レビュー → 実装 → クラス名指し → テスト → レビュー → docs 同期）。欠陥修正用の文面（`Defect-fix clauses` 節。修正前に失敗し修正後に通る回帰テストと、review による修正前の失敗の再確認）も持つが、それがターンに届くのは todolist が欠陥を直す step の本文に写したときだけ。
- **`research`**（`workflows/research.md`）: 範囲の定まった問いに対する証拠ベースの調査向け（method → gather → validate → reason → draft → challenge。1 回目で見つかった欠落を埋める 2 回目は任意）。ターン向けの証拠・範囲の方針も持つが、それがターンに届くのは todolist が spec ファイルをそのターンの入力として渡したときだけ。

## run ディレクトリと成果物

run ごとに `<ws>/tmp/runs/<YYYY-MM-DD>_<slug>/` に run ディレクトリを1つ作る（`<ws>` はセッションを起動したディレクトリで、worktree の中で起動していてもそれ）。作るのは helper の `scripts/run_dir.js` で、名前が使われていれば `-2`、`-3` … を足すので、使用中のディレクトリ（別のセッションのものも含む）を再利用することも、そこに書くこともない。run がこのディレクトリを削除することはない。ここでの run は、起動の最初の run、後続 run、plan を作り直した run のいずれかである。承認前にあなたの求めで書き直した plan は同じ run のまま新しい run ディレクトリに書かれ、その run の散文行（Step -1 の結果、`continues:`）を繰り返し、経路の観測を再利用する。そのため、ひとつの起動が複数の run ディレクトリを持ちうる。中身:

- `NN-<mode>.md` — ターンごとの deliverable を順に。起点ターン `NN` に対して挿入されたターンは、どちらのループのものでも次の空き接尾辞を取る。両方を通ったターンは `05a-decision.md` → `05b-execute.md` → `05c-debug.md` → `05d-execute.md` と読める。ファイル名に mode が入るので、どのループの成果物かは常に一意。abort の後の再実行は `<turn key>-<mode>-attempt<n>.md`（`05-execute-attempt2.md`）に書き、前の試行のファイルは残る。
- 挿入された decision ターン `<key>` には、deliverable と並ぶファイル `<key>-remaining.md`（`remaining-steps` がそのターンの入力として挿入の前に書く）がある。例: `05a-remaining.md`。上の「Decision ループ」を参照。
- run 単位のファイル: `request.md`（あなたの起動メッセージ、または後続 run の入力を、変えずに写したもの。別のステップを求める依頼では、前の run の `request.md` の中身に続けてその依頼）、`<plan id>-table.md`（`plan-table` が書いた plan の表）と `<plan id>-presented`（提示のために表を描くときに同じ helper が書く提示済みの印）、`<plan id>-started`（`start-run` が書く実行の印）、`next-steps.json`（todolist がセッションのタスクのものであるときに保存した `--next-steps` の出力）、`step-design-<n>.json` と `step-design-<n>-reply.md`（step-design の起動とその返答。orchestrator は返答ファイルを読まない）、`steps.md`（ドキュメントのリストがステップでないときに step-design 子が書いたステップ、またはあなたが編集した写し。`step_design.js` が書くもので、手では書かない。承認前に変更を求めた plan や作り直した plan は、新しい run ディレクトリに自分の `steps.md` を持つ）、`split-reasons.md`（ドキュメントのリストをそのまま残すと step-design 子が答えたときの、境界の理由。`step_design.js` が書く）、`input-todolist.md`（あなた自身の文面をそのまま保存する名前のまま）、`plan-change.json` と `<key>-remaining.md`（plan を作り直すときに `plan-change` が書く。`plan-change.json` がある run は以後何も委譲しない。`<key>-remaining.md` は済んでいないステップで、原因のステップを含む）。
- 親の step には `<key>-parent.md`（セッションが行ったことの報告）。
- `<deliverable 名>-last-reply.md`（`05-execute-last-reply.md`）: 1 つの試行が残したセッションや transcript から、スクリプトが写したもの。decision の再実行のとき、および Pi で abort したターンのときに作る（上記参照）。run index は `child-record:` 行にこれを記し、Pi では子ごとのセッションのパスを `child-session:` 行に記す。
- helper だけが書く台帳外の 2 ファイル（`validate` も `audit` も読まない）: `direct-actions.jsonl`（`parent_step.js` の下でセッションが自分で行った作業 1 つに 1 行。時刻、指定の種類 — `context`、`explicit-mode`、`explicit-nl` —、あなたが指定したときはその言葉、変わった tracked ファイル、前後の HEAD）、`.parent-step.json`（`begin` で保存し、`end` まで残る状態）。
- 試行ごとの 1 組のファイル。名前は `<turn key>-<attempt>-…`（`05-1-deny.txt`、`05-1-stop.json`、`05-1-evidence.json`、`05-1-judge-prompt.md`、`05-1-judge.md`。Pi の CLI 経路ではさらに `05-1-pids.json`、`raw/`、`sessions/`）。Pi CLI に渡すメッセージは、短い shell 呼出しの前に書込ツールで UTF-8 の `<turn key>-<attempt>-prompt.md` へ保存し、試行ごとに別ファイルとして残す。judge の短い起動メッセージは `<turn key>-<attempt>-judge-launch-prompt.md` とし、judge gate が生成する指示本文 `…-judge-prompt.md` と区別する。これらも run に保持し、長文の shell heredoc では作らない。
- `index.md` — canonical run index。人間が読む plan と、機械可読な JSONL block をちょうど1つ含む。入れ子の、または prose だけの `index.md` は run index ではない。この block は、plan を提示する前（`--auto` では delegation 前）に contract と初期 plan record を書く:

  ```json
  {"record":"contract","version":"mo-delegation-v2"}
  {"record":"plan","id":"r0","replaces":null,"after_turn":null,"approval_ref":"ap1","contingency_policy_ref":null}
  ```

  初期ターンの `"kind":"planned"` は常にこのliteralであり、modeは別に記録してkindにはしない。続けて次のような planned turn definition を書く — selection に model 要求の出源と文言・適用範囲、解決先を記録する:

  ```json
  {"record":"turn","key":"03","plan":"r0","kind":"planned","step":2,"parent":null,"inherits":null,"inputs":[],"mode":"plan","effort":"ultra","effort_source":"inferred-effort","budget_refs":{"recovery_owner":"03","decision_owner":"03","restart_owner":"03"},"rebinds":null,"amendment_ref":null,"selection":{"source":"skill","request":"(default profile)","scope_ref":"input doc step 2","resolution_ref":"res-03","resolved_model":"opus","granularity":"harness-ref","thinking":{"state":"undisclosed"}},"dispatch_plan":{"route":"native-subagent","args":{"model":"opus"}},"deadline":1800}
  ```

  delegation call が完了または abort した**後だけ**、実際の call evidence を追記する — delegation record は call が実際に渡したものを運ぶ:

  ```json
  {"record":"delegation","id":"d1","owner":"03","owner_kind":"turn","plan":"r0","approval_ref":"ap1","resolution_ref":"res-03","policy_ref":"perm1","route":"native-subagent","actual_selection_args":{"model":"opus"},"call_ref":"raw/03-1.jsonl","reported_model":"opus","reported_thinking":null,"deadline":1800}
  {"record":"attempt","turn":"03","attempt":1,"delegation_id":"d1","reported_status":"ok","effective_status":"ok","file":"03-plan.md"}
  ```

  `dispatch_plan` / `actual_selection_args` は model / effort / 固定解決参照のちょうど1つを運び、actual は call が実際に渡したものであり plan からの後付けではない。`deadline` は turn の承認済みの期限（秒）で、delegation では call が実際に運んだ期限。再実行の期限は直前の attempt と同じで、helper は承認済みの期限と違う初回の call と、直前の attempt と期限が違う再実行を拒否する。解決 model は tier ではない。call 前に停止した run（経路の利用不能、解決変動）は delegation も attempt も残さず、call しても開始しなかった場合は delegation に null の報告を残し、attempt の effective status が分類（`blocked`、`stale-plan`、`aborted`）を運ぶ。分割された1ステップは、同じ番号付き `step` を持つ複数の planned turn key を持ちうる。aborted retry は同じ turn に次の attempt を追加する。index は status、decision 挿入、human decision wait、aborted retry を生じさせた check も記録し、解決・許可・承認の詳細は run ディレクトリの追記専用 `approvals.jsonl` / `resolutions.jsonl` / `policy.jsonl` に置かれ `*_ref` で参照される。挿入されたターン（リカバリ、decision）は plan 自身の承認に乗り、その delegation は plan の `approval_ref` を持つ。別の承認の記録は書かない。
  `scripts/delegation_plan.js validate` / `dispatch-check` / `audit` が台帳の整合性を検査する — データの整合であって証跡の真正ではない。run の3つの証跡ファイルを渡して実行する。証跡が欠ける規則は黙ってskipではなく違反になる。
  JSONL block の上の散文行は、どのフィールドにも入らないものを記録する: `auto:`（起動プロンプトの `--auto` の語をそのまま、または `none`。後続 run では `none`、plan を作り直した run には書かない）、`taskflow-pj:` と `groups:`（plan を提示する前、plan を書くときに書く）、後続 run や plan を作り直した run の `continues:`、`taskflow-task:`（承認時にだけ書く。`prior_runs` が誰も承認していない plan を数えないため）、`worktree:`、`step-design:`（step-design の起動で `step_design.js` が出力する行。出力どおりに写す）。`groups:` 行の形は `groups: <plan id>; <key>[,<key>…]; …` で、`;` が実行順のグループを、`,` が同時に始めるターンを区切る。この行が無ければターンを 1 つずつ順に実行する plan と読む。

  初期 plan は提示の前に書かれるので、その record と証跡ファイルは承認の前に存在する。承認 record はあなたが承認したときに追記されるので、それまでは plan とその source table の `approval_ref` がまだ存在しない record を指し、`validate` / `audit` はその record ができてから実行する。

  名指しされた agent の定義は `policy.jsonl` の `agent` 記録にあり、plan を示す前に agent と scope の組ごとに 1 つ書く: `name`、`scope`、`effective_scope`、`project_trusted`、`source`（`user`、`project`、`built-in`）、`file`、`tools`、`disallowedTools`、`model`、`description`、`state`（`found`、`not-found`、`tools-unknown`）、`grounds`。`tools: null` は全ツールを継承、`tools: []` はツールなしを意味し、同じ name と scope の最後の記録が使われる。記録が持つのはホストが公開するものだけなので、Claude Code では一覧に無い欄はすべて `null` になる。

  `dispatch_plan` は `agent`（Pi では `agent_scope` も）を、`delegation` は `agent` を持てる。call が名指すことを承認された agent と、実際に名指した agent である。無ければ run の既定 agent（契約 record が `default_agent` を持たなければ `general-purpose`。Claude Code の run は持つ）と読み、これらを持たない記録済みの run もそう読む。`dispatch-check` は、保存した call の agent（Pi は `agent` と `agentScope`、Claude Code は `subagent_type`）が plan のものと違うとき、plan が承認していない `agentScope` を Pi の call が持っているとき、承認済みの agent（`general-purpose` 以外。既定が別の agent ならそれも含む）が使える `agent` 記録を持たないターンや、記録が not found または deliverable を書けないと示すターン（Claude Code の call では、`Agent` を外していると記録が示さないターンも）、挿入されたターンの agent が「ステップの agent を選ぶ」の規則を破っているときに拒否する。`validate` と `audit` も同じことを検査し、すべての `agent` 記録の値も検査する。`dispatch-check` はさらに、`plan-change.json` を持つ run のターン、`kind: close` のターン、承認なしでは進まなかった plan の変更の後に作り直した run の最初の委譲（その承認が `user-plan` でない限り）、実行の印が無い run、または印の承認の種類が plan の承認記録と違う run の最初の委譲、`continues:` 行が実在するディレクトリを指さない run の最初の委譲、`mode_source` が `step` なのにそのステップの文面にも `request.md` にも mode の名が無いターン、ソース表が持つ全ステップ共通のブロックを欠く call、表と plan の承認が求める 1 つの承認文以外を載せた call を拒否する。ほかに 3 つの `delegation_plan.js` の操作が台帳と index の散文を読む: `end-report`（「run の終わり方」を参照）、`auto-budget`（`OK auto-budget limit=<N> used=<u>` を出力する。その起動で承認なしに作り直せる plan の数と、作り直した数。実在するディレクトリを指さない `continues:` 行は、ここでも `plan-change` でも拒否される）、`plan-change`（「Decision ループ」を参照。`OK plan-change cause=<key> auto=<yes|no> limit=<N> used=<u> remaining=<path>` を出力する）。`plan-state`・`start-run`・`plan-compare` は待っている plan のための helper で、それぞれ `OK plan-state state=presented run=<dir>`（`state=edited`、`state=none reason=<reason>` も）、`OK start-run plan=<id> approval=<kind>`、`OK plan-compare turns=<n>` を出力する（「提示された plan を走らせる」を参照）。

  検査用インデックスであり、再開可能なスケジューラではない。後続 run は自分の index と台帳を持つ新しい run で、一連の作業を追うには `continues:` 行を辿る。以前の `adaptive-effort-v1` の run は読取り専用で保持される。

これらはランタイム成果物 — コミットしない。

## しないこと

- `execute` ターン周りの rollback / checkpoint / worktree は無い — 作業ツリーの安全はあなたの git 衛生の責務。autonomous な run の前に WIP を commit / stash すること。このスキルは worktree を用意しない。run が（plan 承認の後に限って）作った worktree はその run のものとして保持され、削除は保留と報告される。run が終わった後（`end-report` が `state=ended` を返した後。止まった run や plan を作り直した run は終わっていない。またはあなたが run を破棄したとき）で、かつ別の削除ルール（`run_owned_worktree_removal`）が有効なときに限って削除される。
- **ステップ途中**の中断や再開スケジューラは無い。`--decider=human` の待機はこれの例外ではない — ステップ境界で起きるので、その時点で全成果物はすでに書かれている。後続 run は新しい run であって、再開ではない。
- run の中で plan を変えることは無い。残りのステップを変える回答や、変わったモデルの解決は、その run の委譲を終わらせ、次の plan は自分の表と承認を持つ新しい run になる。
- run の終わりに置くターンは無い。最後の planned ターンの後に未完の作業を探すものは無く、`end-report` が言うのはどのステップが `ok` で終わったかであって、各ステップが頼まれたことをしたかではない。さらに作業があれば後続 run になる。
- 互いに依存するターンや、ファイル・状態を共有するターンは並列に走らせない。非 `ok` の結果が出たら新しいターンは始めず、すでに走っているターンをすべて確定させてから進め、その結果は残す。
- orchestrator がタスクをステップに分けることは無い。`--plan` なしでは todolist が入力に存在している必要があり、そのリストがステップになる。`--plan` では step-design 子がステップを決め、`steps.md` は入力が述べる作業を組み直すだけで、作業を足さない。有効な workflow spec の上に組む後続 run は、spec の行の上にステップを組む。

change-report が「どのファイルを編集したか」と主張する内容ではなく、run の**最終状態**（planned check の再実行）を信頼すること。change-report は自己申告である。

## 関連ドキュメント

- LLM 向け仕様: `SKILL.md`（`skills/orchestrator/` 配下）。
- workflow spec の書き方: 同じフォルダの `WORKFLOW_SPEC_AUTHORING.md`。
- 同梱の spec: `skills/orchestrator/workflows/dev.md` と `skills/orchestrator/workflows/research.md`。
