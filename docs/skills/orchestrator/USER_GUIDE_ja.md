# orchestrator — ユーザーガイド

このガイドは、Claude Code または Pi で `orchestrator` スキルを使う人向けである。入力するもの、表示されるもの、あなたが決めること、その後に起きることを扱う。スキルの実行仕様（`skills/orchestrator/SKILL.md`）やコードを読む必要はない。

## 何をするか

スキルには、**todolist**（実行する指示）とその実行に必要な context を含む文書を渡す。スキルを起動したセッション（以下 **セッション**）は、todolist を**ターンの plan** に変え、各ターンを新しい子セッションで走らせる。

- **ターン**は、1 つの autonomous mode（`survey`、`plan`、`execute`、…）の作業で、role は最大 1 つ。プロンプトは `mode:` ヘッダ（と `role:`）で始まり、その mode のルールを載せる。1 つのターンの中で mode や role を混ぜることはない。
- 走るのは autonomous mode だけ。interactive なステップは `not run` として plan に残り、あなた自身が取りかかる。
- 子は、自分のステップ、読む先行ターンの deliverable、入力文書を受け取る。いずれも絶対パスで渡る。子は run ディレクトリに **deliverable** を 1 つ書き、返答を `status: <status>; file: <path>` で終える。

**セッションとコードが仕事を分担する。**

- **セッション**は判断する。各ステップの mode と role、どのターンを一緒に走らせるか、どのステップが人を待つか、各ターンの model と agent を選ぶ。あなたのメッセージが承認か回答か、ターンの作業がステップの求めることをしているかを決める。
- **コード**（`scripts/delegation_plan.js`）は、承認された plan から導かれることをすべて決める。plan を台帳（`ledger.jsonl`）に固定し、すべての呼出しの引数を導き、次のターンを選び、リカバリと decision のターンを挿入し、すべての上限を適用し、ステップがいつ済み、run がいつ止まるかを決める。セッションは台帳を書かず、コードが返さなかった呼出しを送ることもない。

**run** の流れ: セッションが入力を確かめ、plan を **plan の表**として提示し、あなたの承認を待って走らせる。各ターンの後、コードが証拠（返答、deliverable についての事実、実行されたコマンド、変更されたファイル）を集め、セッションがそれをもとにターンを判断する。最後に**報告**が run を締めくくる。

## いつ使うか

ステップごとに仕事の種類（調査、設計、実装、レビュー）が違う設計文書、plan、handoff、タスクファイルに使う。次のものが欲しいときに向く:

- 各ステップを、あなたが承認した plan のもとで、新しい子が行うこと
- ステップ間の承認ゲート
- 失敗した実装ステップのリカバリ
- 後から調べられる記録

次の場合は使わない:

- ちょっとした編集 1 つや質問: どのターンにも、子セッション 1 つ分の時間と context の固定費がかかる
- interactive な作業: interactive mode は走らない
- セッション自身に作業させたいとき: 代わりにそう言う（「セッションがメッセージをどう読むか」を参照）
- 子セッションの中: そこではスキル自身が止まる

`--plan` なしでは、番号付きリストは書かれたとおりに使われる。例外は「ステップの決め方」にある場合だけ。

## セットアップ

### 必要なもの

- **`node`**: 両方のホストで要る。Claude Code ではさらに `bash`（watchdog と拒否検査に使う）。
- **`git`**: ターンが作業する場所に要る。無いと、snapshot ではターンが変更したファイルを示せず（file tool が書いたファイルだけが載る）、plan の表が警告する。
- **Pi では**、スキルを agent ディレクトリの下に置く: `~/.pi/agent/skills/orchestrator/`、または `$PI_CODING_AGENT_DIR` が設定されていればその下。セッションはスクリプトをそこで探す。
- **Pi では**、3 つの effort それぞれの model 設定を推奨する: `pi.childSession.model.<basic|pro|ultra>Provider`、`…Model`、`…Thinking`（計 9 つ）。設定がそろった effort のターンはその設定で動き、その effort のスキルの profile は使わない。設定が無いと、ターンは profile の model で動く。Pi がそれを受け取るのは `pi.subagent.explicitModels` が開いている間だけ（既定は閉）で、閉じていれば run は承認の前に `blocked` で止まり、何を設定すればよいかを示す。あなた自身が model や thinking の level を指定するときも、同じ経路が要る。
- **Claude Code では**、以下のコマンドは `~/.claude/skills/orchestrator/` を前提にしている。

### 同梱 agent のリンク

`skills/orchestrator/subagents/` には agent が 3 つある:

- **`orchestrator-turn`**: Claude Code でターンを走らせる既定の agent。subagent が持つツールのうち `Agent` 以外をすべて持つので、ターンがさらに委譲することはできない。
- **`orchestrator-step-design`**: 両方のホストで使う、読み取り専用の step-design 子。ツールは `Read`・`Grep`・`Glob`。
- **`orchestrator-reader`**: 両方のホストで使う、読み取り専用の reader（「deliverable を読む」）。ツールは `Read`・`Grep`・`Glob`。

**Claude Code。** 3 つすべてをユーザーの agents ディレクトリにリンクし、新しい Claude Code プロセスを起動する。動いているプロセスは agent 定義を読み直さない。

```bash
mkdir -p "$HOME/.claude/agents"
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-turn.md" "$HOME/.claude/agents/orchestrator-turn.md"
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.claude/agents/orchestrator-step-design.md"
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-reader.md" "$HOME/.claude/agents/orchestrator-reader.md"
```

**Pi。** ターンはホストの `general-purpose` として走るので、リンクするのは step-design 子と reader。`PI_CODING_AGENT_DIR` が設定されていれば、両方のパスは `$HOME/.pi/agent` ではなくそこから始まる。

```bash
mkdir -p "$HOME/.pi/agent/agents"
ln -s "$HOME/.pi/agent/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.pi/agent/agents/orchestrator-step-design.md"
ln -s "$HOME/.pi/agent/skills/orchestrator/subagents/orchestrator-reader.md" "$HOME/.pi/agent/agents/orchestrator-reader.md"
```

**ターンまたは step-design の定義が無いと**、スキルは plan を作る前に `blocked` で止まり、リンクのコマンドを表示する。`general-purpose` で代用することはない。Claude Code では、`orchestrator-step-design` が一覧にちょうど `(Tools: Read, Grep, Glob)` で載っていなければならない。

### 開始時の確認と headless 実行

どの起動も、2 つの確認から始まる。

**probe。** セッションはシェルコマンドをちょうど 1 つ実行する:

```
echo "harness-probe:[${CLAUDE_CODE_SESSION_ID:-}]"
```

角括弧の中に値があれば Claude Code、空なら Pi。コマンドが実行できなければ run は止まる。ホストを推測することはない。

**子の確認。** Pi では、セッションは自分自身が委譲された子かどうかをホストに尋ねる。子であれば、スキルはそこでは動けないと伝えて止まる。タスクに何が書かれていても同じ。`delegation_contract` ツールの無い Pi セッションは `blocked` で止まる。Claude Code では子に `Agent` ツールが無いので、何かを委譲する前にその plan が拒否される。

**対話の Claude Code** では、probe の許可を求められることがあり、各ターンの watchdog（下の 3 番目の項目）でも再び求められることがある。watchdog の許可確認にはすぐに応じること。120 秒以内に確認されない呼出しは run を止める。`default` や `acceptEdits` の mode の対話セッションが、headless と同じように watchdog を即座に拒否するかどうかは試していない。

**headless の Claude Code。** headless の run（`claude -p`、ラッパー、入れ子の run）は尋ねることができないので、次の 3 つが要る:

1. **probe そのものに対する、文字どおりの allow rule。** run が読む設定ファイルに書く:

   ```json
   { "permissions": { "allow": [ "Bash(echo \"harness-probe:[${CLAUDE_CODE_SESSION_ID:-}]\")" ] } }
   ```

   または `--allowedTools 'Bash(echo "harness-probe:[${CLAUDE_CODE_SESSION_ID:-}]")'`。シェルが `$` に触れないよう単一引用符で囲む。変形（`printf`、別の引用のしかた、`$VAR`）に対するルールは一致しない。
2. **`--add-dir` で追加したスキルディレクトリ。**
3. **`--permission-mode auto`。** どのターンも `exec bash <skill dir>/scripts/watchdog.sh --deliv … --desc "…" --deadline …` で watchdog を起動する。Claude Code は、完全一致の allow rule があっても、`default` と `acceptEdits` の mode、および `--permission-prompts none` ではこの行を拒否し、`auto` では許可する。セッションが実際に `auto` で動いている必要がある。これに対応しない親 model は `default` に戻り、watchdog はやはり拒否される。拒否される環境では、run は最初のターンで止まる。

```bash
claude -p "Use the orchestrator skill on /abs/path/plan.md --auto" \
  --permission-mode auto \
  --add-dir "$HOME/.claude/skills/orchestrator" \
  --allowedTools 'Bash(echo "harness-probe:[${CLAUDE_CODE_SESSION_ID:-}]")'
```

プロンプトは `-p` の直後に置く。`--add-dir` と `--allowedTools` は複数の値を取るので、後ろに置いたプロンプトを飲み込んでしまう。Windows の Git Bash では、`/` で始まるプロンプトがパスに書き換えられることがあるので、言葉で始める。

**拒否の検査と停止の観測のための allow rule。** Claude Code では、セッションが試行ごとにこの 2 つのコマンドを走らせ、どちらも `--session <id>` を取る。これはその試行を送ったセッションの id で、引き継いだ後は今のセッションとは限らない。

```
bash <skill dir>/scripts/deny_scan.sh --desc "<call id>" --session <id>
node <skill dir>/scripts/stop_observe.js cc --stem <stem> --desc "<desc>" --session <id> --task-stop <…> --cause <…> --deadline <…>
```

`--session` なしのコマンドに固定した rule は一致しなくなる。headless の run でこの 2 つに allow rule が要るときは、各パターンの末尾に引数を受けるワイルドカードを付ける。例: `Bash(bash */orchestrator/scripts/deny_scan.sh *)`、`Bash(node */orchestrator/scripts/stop_observe.js *)`。この 2 つのパターンは実ホストで未検証（`LIMITS.md`）。

headless の run には誰も答えない。`--auto` なしでは plan の提示で終わり、ゲートや decision の質問では run を待たせたままセッションが終わり、得られない承認があれば `needs-human` で止まる。**新しいセッションで使うのがよい**: 起動からセッションが終わるまで、対象についてのスキルの規則が効き続けるため。

## 起動

Claude Code: `/orchestrator path/to/plan.md`、または「path/to/plan.md に orchestrator スキルを使って」。Pi: `/skill:orchestrator path/to/plan.md`。フラグは同じメッセージに書く。

### 入力文書

- **形式は自由**で、パスで渡す。セッションは全文を読む。子が受け取るのはパスで、本文を貼り込まれることはない。
- **ステップは番号付きリストそのまま。** ステップは行頭の `1.` または `1)` と空白で始まり、次の番号行まで続く（入れ子のリストも含む）。最後のステップはその節（またはファイル）の終わりまで続くので、そこではリストの後に何も置かない。ステップを始めるのは、行頭にあり、code fence の外にある番号行だけ。セッションは、リストを含む節を（見出しで）名指すか、ファイル全体を名指す。
- **リスト行がまったく無い**: 文書全体が、その全文で 1 ステップになる。
- **箇条書きだけ**（`-`、`*`、`+` で、番号行が無い）: 拒否される。ステップに番号を振るか、`--plan` で起動する。セッションが番号を振ることはない。
- **起動メッセージに書いた todolist** は、メッセージから先頭のトークン（スキルの呼び出し、`pj:<name>`、フラグ）を除いた残りが、そのまま `<run dir>/input-todolist.md` に保存され、文書として使われる。`init` は保存した文面が `request.md` の連続した一部であることを確かめ、違えば拒否する（exit 64）ので、セッションが自分で todolist を書くことはできない。
- **`Common to every step:`。** 最初の番号行より前の文は通常の context で、ターンは文書を通じてそれを読む。そこにある、空行でも見出しでもない最初の行がちょうど `Common to every step:` であれば、その後ろから最初の番号行までの行が、すべてのターンのプロンプトに入る。この印は単独で 1 行を占める: `Common to every step: run the tests` は通常の context になる。後ろに何も無い印は、文書の不備として拒否される。

```markdown
Common to every step:
Work in C:/work/importer. Never push.

1. Survey how the importer handles empty rows. (effort: basic)
2. Design the fix and its tests. A person approves the design before it is built.
3. Implement the design. (model: opus)
```

### Step 0 ゲート

plan を作る前に、セッションは次の場合に入力をリジェクトし、何も書かない:

- 指示・ステップ・todo が 1 つも無い
- ステップが曖昧で、実行することも mode に対応付けることもできない
- 実行に必要な context が欠けている

**ゲートの判断。** 後の 2 つはセッションの判断である。別のステップや後の run が生む結果は前提であって、欠けた context ではない。文面がターンの契約（たとえば status 行の位置）と食い違うステップはリジェクトしない。実行時には契約が勝つ。

**リジェクトするとき**、セッションはステップと欠けている context を名指す。ギャップを埋めることはしない。2 つめか 3 つめでリジェクトしたときは、`--plan` なら代わりに質問から始められることを添える。

**`--plan` のとき**、リジェクトするのは 1 つめだけ。どんな作業を求めているかがわからないとき、セッションは欠けているものを名指して質問する。あなたの次のメッセージは、同じフラグのまま同じ起動を続ける。作業の分け方を質問することはない。

### フラグ

| フラグ | 効果 |
|---|---|
| _(なし)_ | plan を提示し、あなたの実行コマンドを待つ。 |
| `--auto[=N]` | 最初の plan を、step-design 子が書いたステップも含めて提示せずに始める（`Start: automatic`）。model 解決の変化以外の理由で作り直された plan も、`N` 個まで同じく始める。`--auto` は 2、`--auto=0` は最初の plan だけを進める。対象になるのは完全一致で固定された plan だけ（「承認と実行」を参照）。 |
| `--replans=N` | 最初の plan は提示される。承認した後、作り直された plan が `N` 個まで提示なしで始まる。`--auto` とは併用できない。どちらも無いときの上限は 0。plan の元が taskflow のタスクの Next Steps なら 2。 |
| `--until=<step>` | 提示済みの plan を始めるときだけ: その番号のステップまで走らせて待ち、尋ねる（「実行コマンド」を参照）。 |
| `--release-gates[=<turn key>,…]` | plan を始めるときだけ: 人の承認ゲートを先に答える。全部か、対象が挙げたターンのもの（「人の承認ゲート」を参照）。 |
| `--plan` | 渡されたものが何であれ、step-design 子がそこからステップを決める。plan は提示され、後の実行コマンドが走らせる。 |
| `--roles`, `--roles=always` | すべてのターンについて role を推論する。既定では推論せず、todolist が明示した role はそのまま使う。 |
| `--workflow=<name>` | `workflows/<name>.md` をガイダンスとして読み込む。文書の中で名指した spec も同じ扱い。 |
| `--decider=human\|llm` | `needs-decision` と、子のほかの「答えられる報告」に誰が答えるか: あなた（既定）か、挿入される `review-dev` の decision ターン（人が要るものはあなたに回す）。 |
| `--model=<ultra>,<pro>,<basic>` | model の要求。effort ごとの 3 つの値（空の枠は要求なし）か、run 全体に当てる 1 つの値。 |

**コードがフラグを読む仕組み。** セッションは、起動メッセージのトークン（`--auto`、`--replans`、`--decider`、`--until`、`--release-gates`）をそのまま `init` に渡す。`init` は各トークンが `request.md` にそのままの形で現れることを確かめ（現れなければ exit 64）、意味はコードが読む。セッションが意味を述べることはもうない。セッションが渡し忘れたトークンは検出できない。`--plan --auto` は許され、提示なしで走る。

**run を始めるときに渡す設定。** `--auto`、`--replans`、`--decider` は、実行コマンドや、止まった run を続ける依頼の冒頭のトークン列（パスと本文より前）にも書ける（`--decider=llm <run dir>`、`--decider=llm 続けろ`）。そうすると、その run の設定が plan の値より優先され、その run を継続する plan と後続 run が引き継ぐ。設定を変えた開始では、`approve` と `report` が `Settings:` 行を出す。前者をあなたに伝えるようにはセッションに指示していないので、いつでも読めるのは `report` のほう。コードはこれをセッションからではなく、あなたの言葉から読む:

- パスの後ろや本文の中にある plan のトークンは適用されない。実行コマンドでは開始が止まる（`needs-human`）。冒頭に置くか、言及のつもりならバッククォートで囲む。継続の依頼では、plan が警告つきで承認待ちになる;
- バッククォートやコードブロックの中のトークンは言及で、読まない;
- 作り直しの上限は、run の連鎖がすでに使った回数から数えるので、継続 plan に付けた上限では残りが無いことがある。

冒頭のトークン列にあるトークンは、設定のつもりでなくても適用される。

`--agent` は無い。ステップの `(agent: NAME)` か、起動メッセージの言葉で指定する。フラグが `--` を使うのは、`mode:` や `role:` のトークンだと role-mode の hook に取られてしまうため。

**次のものは plan を作る前に止まる:**

- `--auto` と `--replans` の同時指定（exit 1 で拒否）
- 起動メッセージにそのままの形で無いフラグのトークン（exit 64）
- `--model=` と自由文の model 要求の併用
- 値が 2 つ、または 4 つ以上の `--model=`
- 起動メッセージにある、autonomous mode を名指す `mode:` のトークン。このトークンは「自分でやれ」という意味で、委譲されたターンを求める起動には載せられない。

## Mode とステップの metadata

### Mode

| 種類 | Mode | 扱い |
|---|---|---|
| Autonomous | `survey`, `plan`, `execute`, `debug`, `review-process`, `review-dev`, `review-doc` | ターンとして走る。「実装」は `execute`。 |
| 明示指定のみ | `auto-survey`, `auto-plan`, `auto-execute` | 文書のステップの最初の行にその語があるときだけ使う。推論はしない。その mode 自身の本文で走り、それ以外の点は元の mode に従う。 |
| Interactive | `ask`, `discuss`, `brainstorm`, `organize`, `explain` | 走らない。`<mode> / not run` と示され、あなたが始める。 |

**親ステップ。** どの autonomous mode の作業でもないステップは、セッション自身が行うことがある。その mode は表では `—`、報告では `parent` と示される。グループの中で単独で走り、どのターンもそれを入力として読まない。

**分割。** ステップを複数のターンに分けるのは、mode・role・authority、または明示された model・thinking・agent が 1 つのセッションに収まらないとき、あるいはあなたが分割を求めたときだけで、ファイル、ツール呼出し、deliverable の名前では分けない。分割された各ターンは自分の `Part` を持つ。明示値を変えたいときは、別々の番号付きステップに書く。

**ターンが受け取るもの:** 呼出し自身の文は短く、`mode:`（と `role:`）ヘッダとその mode のルール、最初に task ファイルを読むよう子に伝える 1 文、最後の行の形だけを持つ。残りは run ディレクトリにあるターンの task ファイル `<key>-task.md`（ターンの 2 回目の試行には `-attempt<n>` が付く）にあり、その sha256 は試行の記録に残る: metadata を除いたステップの本文である `Task:`（分割なら `Part:` も）、`Common to every step:` のブロック、`plan`・`survey`・`execute` のターンには何が承認されたかを述べる 1 文、入力と文書を挙げた `Context to read:`、project があれば project のブロック、deliverable のパス、返答の契約。

**返答の契約:**

- 返答の最終行は status 行。`failed` は `execute` だけが使う。
- `execute` のターンは、行った検証を `## Verification` の下に記録する。
- `execute` のターンは、ステップが名指す検査を名指された所で流し、結果で次にすることが変わる検査だけを足す。各検査とその結果（無ければその理由）を `## Verification` に記録し、ほかに流す価値があると考える検査は、流さずに理由とともに挙げる。
- 小さな変更は file 編集の tool で行う。script を書くのは、多数のファイルを同じ規則で書き換えるときだけ。
- ターンは、起動から数えた期限を秒で伝えられる。ホストはそこで終わらせ、返答は残らないので、長く掛かりうるコマンドは background で走らせ、期限の前に報告する。
- 権限の拒否は `blocked` を意味する。
- 許可されていない不可逆な作用や外向きの作用（push、公開、削除、送信）は行わず、ターンは `blocked` を返す。

### ステップの metadata

metadata はステップの**最初の行**の、番号の後に置く。各キーは最大 1 回。2 行目以降にあれば通常の文になる。印は `Task:` 行からは取り除かれる。

| 印 | 意味 |
|---|---|
| `(model: VALUE)` | model の要求。ここに `basic`、`pro`、`ultra` を書くと拒否されるので、`(effort:)` を使う。 |
| `(effort: basic\|pro\|ultra)` | ステップの effort。 |
| `(thinking: LEVEL)` | `off`、`minimal`、`low`、`medium`、`high`、`xhigh`、`max` のいずれか。 |
| `(workflow-step: ID)` | ステップを、有効な workflow spec の行に結び付ける。複数の行の仕事をするステップは `(workflow-step: implement, integration-test)` のように主の行を先頭にして並べる。 |
| `(pj: NAME\|none)` | ステップの taskflow project、または無し。 |
| `(agent: NAME)` | そのステップのターンを走らせる agent。 |

次のものは承認の前に run を `blocked` で止める: 空の値、重複したキー、一覧に無い effort や level、未知または重複した workflow ID、解決できない project。

### effort と model

**effort** は次の順で決まる:

1. ステップの `(effort:)`
2. `(workflow-step: …)` が先頭に名指す workflow の行（その行が effort を固定しているとき）
3. セッションの分類。判断がつかなければ `pro`

ファイル数、ツール呼出しの数、mode 名、deliverable の長さは、それだけでは effort を上げない。

**model** は、それを決める最初の出所から取る（`references/delegation-contract.md`）:

1. **実行時（runtime）**: 起動メッセージでの要求（run 全体、ステップごと、effort ごと）、`--model=`、ステップの `(model:)`。起動メッセージは文書より優先する。1 つの出所からの食い違う 2 つの要求は、あなたに尋ねる。model を決めてしまう要求は、effort を空のままにする。
2. **実行環境（environment）**: ホストの子 model 設定（`pi.childSession.model.*`）。Pi は effort ごとに公開し、Claude Code にはこの設定が無い。そのターンの effort に設定があれば（configured）それを使い、profile は使わない。存在するが使えない設定（不正、曖昧、観測できない）は run を `blocked` で止める。次へ落ちるのは、設定が無いか未設定のときだけ。この順序に反する selection（設定があるのに profile、設定が無いのに設定を指す）を持つ plan は拒否される。
3. **スキル（skill）**: `references/execution-profiles.md` のその effort の cell。別の effort へのフォールバックは無い:

   | Effort | Claude Code | Pi | Pi thinking |
   |---|---|---|---|
   | `basic` | `haiku` | `pi-claude-agent-sdk/haiku` | `medium` |
   | `pro` | `sonnet` | `pi-claude-agent-sdk/sonnet` | `high` |
   | `ultra` | `opus` | `pi-claude-agent-sdk/opus` | `xhigh` |

**解決と selection。** 要求は、ホストが公開するものに対して解決される。その一致は次のいずれか:

- `exact`: profile の cell、または model を正確に名指す要求
- `alias`、`prefix`、`series`、`nl-interpret`（普通の言葉）: `Warning:` が付き、あなたの承認が要る

Claude Code では、呼出しが運ぶのは `sonnet`、`opus`、`haiku`、`fable` のいずれか。別のホストだけが知る名前は変換せず、run を `blocked` で止める。同じ要求に乗るターンは、名前の付いた 1 つの **selection** を共有する。

**勝った出所が動かせないとき。** Pi が model 名や thinking の要求を受け取るのは、明示モデルの経路（`pi.subagent.explicitModels`、既定は閉）を通すときだけで、effort だけで頼む要求に経路は要らない。勝った出所が経路を要し、それが閉じていれば、run は承認の前に `blocked` で止まり、そう伝える。別の出所へ移ることはない: あなたの要求を捨てることも、代わりに親自身の model を使うこともしない。profile の場合、メッセージは出所の優先順に 2 つの手を示す: その effort の `pi.childSession.model.<effort>Provider` と `…Model` を設定する（すると環境が勝ち、plan は作り直す）、または経路を開く。

### thinking

**Pi では**、thinking を呼出しごとに固定する。

- **要求の出所:** 起動メッセージ、ステップの `(thinking:)`、または `:<level>` で終わる model 要求（`gpt-6.2-sol:xhigh`）。最後のものは 2 つの要求として数える。普通の言葉は `nl-interpret` として解決され、承認が要る。
- **要求が無いとき:** profile の model はその `Pi thinking` の cell を、実行環境の model はそれ自身の設定を取り、実行時の model は何も取らない。
- **要求した level をホストがそのとおりに結び付けられないとき**（またはそのビルドが thinking をまったく固定できないとき）、run は `blocked` で止まる。level を下げたり外したりすることはない。

**Claude Code には**呼出しごとの thinking が無い。thinking の要求は、`:<level>` の接尾辞も含め、承認の前に run を `blocked` で止める。selection は `thinking undisclosed` と示される。

### agent の選び方

**既定の agent と名指しした agent。** 既定の agent は、Claude Code では `orchestrator-turn`、Pi では `general-purpose`。別の agent は、ステップの `(agent: NAME)` か起動メッセージで名指す。起動メッセージは文書より優先する。セッションは各 agent を、ホストが公開するものから読む: Claude Code では agent の一覧、Pi では resolver（project の agent は信頼済みの workspace でだけ認める）。agent のファイルや設定を読むことはない。

**次の場合、agent は使えず**、plan は拒否される:

- 見つからない
- わかっているツールに、書込ツールもシェルも無い
- Claude Code で、subagent を起動できる。`Agent` を外していなければならない: `disallowedTools: Agent`、または `Agent`・`Task`・`*` を含まない `tools` の一覧。

そのため、Claude Code では組み込みの `general-purpose` がターンを走らせることはない。そこで使いたいほかの agent も `Agent` を外す必要がある。agent が拒否されると、セッションは別の agent と既定の agent のどちらを使うか尋ねる。

**警告だけのもの:** 未知のツール（Pi）、求めたのと違う scope（Pi）、ターンのものと違う `model:` の宣言。どの場合も呼出しは承認された model を運ぶが、最後の警告があると `--auto` は plan を始めない。

**承認が覆わないもの:** plan の後に変わった定義と、Claude Code の一覧が示さないキー（`permissionMode`、`hooks`、`mcpServers`）。

**挿入されたターン。** 診断と decision のターンは既定の agent で走る。やり直しのターン（re-execute と re-run）は、繰り返す元のターンの agent で走る。

## plan の表

`init` は `OK init plan=r0 hash=<hash> items=<n> turns=<n> gates=<n>` と表を出力し、表は `<run dir>/r0-table.md` にも保存される。セッションは `Plan` の行から先を変えずに貼る。plan はそれぞれ自分の run ディレクトリを持ち、名前は `r0`。上の例の文書での抜粋（ステップ 2 と 3 の行と selection。hash とステップの文面は短縮）:

```
Plan r0 (hash 7c3a…)

| Step | Turn | Mode / Role | Part | Inputs | Deliverable | Gate | Agent | Model | Deadline | Project | Split | Group | Runs |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 2: Design the fix and its tests. … | 02 | plan | — | 01 | 02-plan.md | gate: holds 03 | default | s-pro: sonnet (exact; thinking undisclosed) | 1200s | none | — | 2 | always |
| 3: Implement the design. (model: opus) | 03 | execute | — | 02 | 03-execute.md | held by the gate on 02 | default | s-opus: opus (exact; thinking undisclosed) | 1800s | none | — | 3 | always |

Route: native subagent on Claude Code (available); default agent orchestrator-turn
Agent orchestrator-turn: found, listed, all tools, without Agent
Selection s-opus: opus (exact; thinking undisclosed); runtime request "(model: opus)"; harness-ref
Selection s-pro: sonnet (exact; thinking undisclosed); skill request "profile pro"; harness-ref
Start: presented (default)
Re-plans: 0 (default)
Decider: human (default)
Cost forecast: source items 3, plan steps 3, delegations 3, parent steps 0, conditional 0, groups 3, step-design launches used 0
Work place: C:/work/importer
Changed files: observed in C:/work/importer
Same todolist: none
Human gate: turn 02 must be approved by a person before turn 03; basis: "A person approves the design before it is built."
```

### 列

**Turn** はキー（`01`、`02`、…）、**Inputs** は読む deliverable のキー、**Deliverable** は run ディレクトリでのファイル、**Deadline** は秒数、**Group** はグループ（同じグループのターンは並べて走ることがあり、グループは順に走る）。そのほかの列:

| 列 | 示すもの |
|---|---|
| Step | 番号と最初の行。全文は `steps.md`（あれば）を読む。 |
| Mode / Role | mode と ` / <role>`。interactive なステップは `<mode> / not run`、親ステップは `—`。 |
| Part | 分割されたステップのうちの担当分。 |
| Gate | 人が承認すべき作業には `gate: holds <keys>`、それを待つターンには `held by the gate on <key>`。 |
| Agent | `default`、または名前（Pi では `[scope]` 付き）。 |
| Model | `<selection>: <model> (<match>; thinking <level or state>)`。 |
| Project | taskflow project、または `none`。 |
| Runs | `always`、または前のステップを待つステップ（`(when: N)`、`steps.md` だけ）の `only when step <n> leaves work`。N のステップが `followup <step>: none` を報告し、親がそれを受け入れたとき、そのステップは省略される。 |
| Split | そのステップの前の境界について step-design 子が付けた理由（`boundary`、`review`、`parallel`、`capacity`、`deliverable`、`user`、`approval` と文。`user` と `approval` はあなたの言葉を引用する。この一覧にない名前は `init` が拒否し、step-design 子がステップを作り直す）。`none needed (marks)` または `(run condition)`、`edited by the user`、それ以外は `—`。 |

### 表の下の行

| 行 | 確かめること |
|---|---|
| `Route: native subagent on <host> (available); default agent <name>` | ターンはホスト自身の subagent ツールを使う。経路が使えなければ plan は拒否される。 |
| `Agent <name>: <state>, <source>, <tools>[, without …]` | 使う agent ごとに 1 行。そのツールは作業に合っているか。 |
| agent の `Warning: …` | 未知のツール、別の scope、または違う model の宣言。`--auto cannot start this plan` で終わるのは最後のものだけ。 |
| `Environment: basic <state>; pro <state>; ultra <state>` | Pi のみ: plan を作った時点で観測した、effort ごとの子 model 設定（`configured` は model と thinking つき、`absent`、`unset` など）。設定がある effort のターンは、`skill` ではなく `environment` の selection を示しているはず。 |
| `Selection <name>: …; <source> request "<words>"; …` | 各 model の出所（`runtime`、`environment`、`skill`）を、あなたの言葉で示す。 |
| `Warning: selection <name> matched its request as <match>, not exact: --auto cannot start this plan` | それは意図した model か。 |
| `Warning: marks the document gives and no step carries (document item <n>: <marks>): --auto cannot start this plan` | あなたの文書から書かれたステップが、あなたが書いた `(model:)`、`(thinking:)`、`(agent:)`、`(pj:)`、`(workflow-step:)`、auto-* の印を落とした（継続 plan では、そのステップが元にする項目の印と、`step <m> of <run>: <marks>` として、引き継ぐ前の run のステップの印）。その印なしで走らせてよいときだけ承認する。 |
| `Start:`, `Re-plans:`, `Decider:` | `presented` か `automatic`、自動での作り直しの上限（0 は無し）、`human` か `llm`。それぞれに出所が付く: `<token> from request.md`、`<token> carried from <run>`、`taskflow task default`（taskflow のタスクの作り直しのみ）、`default`。 |
| `Cost forecast: …` | 元の項目、plan のステップ、委譲、親ステップ、グループ、使った step-design の起動。ループで挿入されるターンは見込まない（`conditional 0`）。 |
| `Work place:`, `Changed files: observed in <repo>` | ターンが作業する場所。編集するターン（`execute`、親ステップ）が変更したファイルが記録される。 |
| `Warning: the changed files of turn(s) … cannot be observed (<reason>)` | git の作業ツリーが無いか、作業場所が無い。snapshot ではそれらのターンの変更ファイルを示せない。子の記録が読めるときは、子が file tool で書いたファイルだけが載る（scope `tool-calls`）。コマンドによる変更は含まれず、空でも変更が無いとは限らない。 |
| `Continues:`, `Carries:`, `Basis:`, `Warning: …; this plan waits for the user's approval` | 継続 plan（「run の後」を参照）: 承認なしで始めてよいか、各ステップが引き継ぐ前の run の未完のステップ（その 1 行目つき）、回答に依るステップ、前の run と対応が取れなかった部分、止まった run なら終わりが確かめられない試行、解かれていない `--until` の範囲、適用されなかった依頼の plan のトークン。 |
| `Same todolist: none` または run ディレクトリ | `<ws>/tmp/runs/` にある、同じ todolist（同じ文面、または同じ taskflow のタスクファイル）の開始済みの run。作業はもう済んでいるかもしれない。済んだ作業をタスクに書き戻して settle したタスクの run は載らない。あなた自身が実行コマンドで承認した run は、自動での開始を止めない。 |
| `Unmatched runs: N` | この run ディレクトリと並ぶ、読めなかった run ディレクトリ（たとえば以前のバージョンのスキルのもの）。 |
| `Unreleased scope: --until=N (…)` | 継続 plan のみ: 前の run の `--until` の範囲が解かれておらず、範囲の外のステップが並ぶ。plan は提示される。 |
| `Human gate: turn X must be approved by a person before turn Y; basis: "…"` | X の作業が受け入れられた後、run は待ってあなたに尋ねる。この行はゲートの出所を引用する（「人の承認ゲート」を参照）。あなたのものか確かめる。 |

### その下にセッションが書くもの

- **パス**: `r0-table.md` のパス、step-design 子がステップを書いたときは `<run dir>/steps.md` のパス（ステップを全文で持つ）、run ディレクトリのパス。
- **`Warnings:`**（または `none`）: 表が示せないもの。例: workflow spec から外れるステップ、git が無視しない run ディレクトリ（`.gitignore` に `tmp/` を足す）、その mode の選択を委ねる auto-* のステップ、後のステップの結果を報告するステップ。ステップの一部を飛ばす、と告げることはない。その部分は独立したステップになるか、先にあなたに尋ねる。
- **plan の走らせ方**。taskflow のタスクなら、そのタスクファイルと、セッションがそれに紐づけられた時刻。

## ステップの決め方

**書かれたとおり**: 既定では、番号付きリストを変えずに使う。

**step-design 子が決める**のは、次の場合だけ:

- `--plan` のとき
- plan の提示の後に、あなたが言葉で別のステップを求めたとき
- 文書にも前のリストにも無い作業を求める後続 run（workflow spec の有無を問わない）
- plan を作り直した run、または止まった run を続ける plan

**子について。**

- `orchestrator-step-design` として effort `ultra` で走る。model の一致が `exact` でなければ、`--auto` でもあなたの承認を待つ。run 全体、または `ultra` への model 要求は、ターンと同じようにこの子にも効く。
- その model を解決できないときは、plan を作る前に `blocked` で止まり、2 つの出口を示す: `ultra` の設定を直す、またはこの起動で model を名指す（起動での要求は環境の設定に優先する）。下位の出所に落ちることはなく、あなたが頼まない限りセッションが自分で plan を書くこともない。
- 期限は 1200 秒で固定。
- Claude Code では会話を見ないので、セッションがあなたの言葉を収めたファイルを渡す。Pi では会話を引き継ぐ。
- 返答はコードが検査する。読み取りツール以外を持っていた子は拒否される: plan を作り直す前に作業ツリーを確かめること。受け取られなかった返答には、もう 1 回だけ起動し直す。2 回目も失敗すれば run は `needs-human` で止まる。子に関するものは何も台帳に入らない。

**返すもの**は次のどちらか:

- 「リストがそのままステップ」。境界ごとの理由を `split-reasons.md` に付ける（Split 列）
- `<run dir>/steps.md` に書いた自分のステップ: 番号付きリスト 1 つ。先頭に任意の `Common to every step:` ブロック、ステップの間に見出しは無く、各境界に `(split: <reason>)` の印と `split-reason:` の行。

表は最初の行しか示さないので、承認する前に `steps.md` を読む。

**`steps.md` の metadata。** ステップが `(model:)`、`(thinking:)`、`(pj:)`、`(agent:)` を持てるのは、文書のステップが同じ印を持つときだけ。auto-* の mode を持てるのは、元になった文書のステップがそれを持つときだけ。spec が有効なら、spec が挙げる ID について `(workflow-step: ID)`（複数の ID を 1 つの印に並べてもよい）を足せる。`(effort:)` は自由。ステップの末尾に `(when: N)` を付けられる。N はそのステップが入力に取る前のステップで、そのステップが仕事を残したときだけ走る。taskflow のタスクの Next Steps から書いたステップは、どれも最初の行の末尾に `(from: <項目番号>)` を付けて元の項目を名指す。run の作業をタスクに書き戻せるようにするためである。

**検査されないこと。** `steps.md` があなたの作業をすべて残し、何も足していないかは、何も検査しない。それを読むのはあなたである。

**`steps.md` の編集。** 提示された plan の `steps.md` は編集してよく、編集したらセッションに伝える。セッションはそのファイルを新しい run ディレクトリに写し、そこから plan を作る。Split 列は `edited by the user` を示し、境界の理由は検査されない。文書のステップに無い metadata は、それでも拒否される。タスクの Next Steps から書いたステップに `(from: …)` を付けずに残しても受け付けられるが、その run の作業はタスクに書き戻されない。セッション自身が `steps.md` を書いたり編集したりすることはない。

## 承認と実行

### 実行コマンド

実行コマンドとは、提示された plan を走らせるよう求めるあなたのメッセージのこと。提示への返答でも、同じセッションの後のメッセージでもよい。別のセッションからは、plan の run ディレクトリを名指すメッセージか、その run の記録ファイル（`<plan>-table.md`、`steps.md`、`request.md`、`init-input.json`、`ledger.jsonl`、`remaining.md`。deliverable は入力文書として扱われる）を名指すメッセージが数えられる。そのセッションは先に自分の開始時の確認を行い、コードが run の状態を読んで 1 つの動作を返す（「別のセッションから run を続ける」を参照）。run ディレクトリは、そのセッションの起動ディレクトリ `<ws>` の `<ws>/tmp/runs` の直下になければならない。どの plan のことか判断できないとき、セッションは表をもう一度示して待つ。あなたが与えていない承認を記録することはない。`--auto` なしでは、plan が待ったままになるのは正しい結果である。

**`approve` が拒否するもの:**

- **plan の後に変わった入力**（文書、または `steps.md` の元になった文書）: plan が作り直される。
- **この plan の提示の後に、その todolist を別の run が始めた plan**: run は `needs-human` で止まる。
- **すでに始まっている plan:** セッションはそのまま走らせる。

**作業の範囲を限る。** 実行コマンドが、提示された plan の最初の N ステップまでに作業を限るとき（「step 10 まで進めろ」）、セッションは `--until N` で承認する。範囲が曖昧なとき、またはこの形で表せないときは、承認の前に尋ねる。N より後のステップは送られない。N までのステップが済むと run は待ち、先へ進めるかを尋ねる: 承認で範囲が外れ、却下は再 plan、「止める」で run は終わる。セッションが範囲を読み違えても、コードにはそれが分からない。`approve` と `report` は適用した範囲を印字するので、確かめる。範囲が解かれないまま再 plan または停止した run の続きの plan は、提示されてあなたを待ち、自分では始まらない。範囲そのものは運ばれないので、必要ならその承認で改めて指定する。

### 別のセッションから run を続ける

最初のセッションを閉じた後などに、run ディレクトリ（または記録ファイル）を名指して、新しいセッションで plan や run を引き取れる。コードが run の状態で決め、セッションは返された動作を行う:

| run の状態 | 起こること |
|---|---|
| 提示済みで未開始 | あなたのメッセージが実行コマンドになる: 表を貼り、待たずに始まる。同じ todolist のより新しい plan に置き換えられた plan は、新しい run を名指して拒否される。 |
| 実行中または待ちで、終わり不明の試行が無い | 次の動作から続く。 |
| 実行中で、終わりが確かめられない試行がある（有効な予約、送信済みで返答の無い呼出し、あきらめた試行、確認できない停止） | 引き取らない: セッションはその試行を名指し、予約だけなら失効する時刻も示す。失効は子が止まったことを意味しない。 |
| 作り直し済みで未継続、または残りのターンのある停止 | 継続 plan（「run の後」を参照）。 |
| 終わっていて、タスクの書き戻しが済んでいない、または `settle` だけが残る | 書き戻し。本文がすでに置き換え済みなら `settle` だけ。 |
| それ以外の終わった run | report と、run は終わっているという一言。 |

- **駆動セッション。** run を駆動するセッションと引き継ぎの時刻はコードが記録する（id は Claude Code では `CLAUDE_CODE_SESSION_ID`、Pi では `PI_SESSION_ID` から読む。読めないときは照合を省き、report にそう出る）。引き取らずに別のセッションから続けようとするメッセージは、駆動セッションを名指して拒否される。別のセッションが始めた plan の承認も同じ。ターンの途中で最初のセッションを閉じるとその試行は終わり不明になり、予約が失効するまで引き取れない。
- **別のホスト。** Pi と Claude Code で run は分かれない。ターンの model の要求がすべて新しいホストで完全一致に解決し、各 agent がそのホストの検査を通れば、別の harness でも続けられる（model の id は変わってよい）。コードがその移動を記録し（`rebind`）、ターンごとの旧 → 新の model を印字し、承認は求めない。1 つでも解決しなければ、コードがそのターンを名指し、run は最初の harness か新しい plan でしか続けられない。ホストが拒否した呼出しは別のホストに移されない。引き取った Claude Code の run の拒否の検査と停止の観測は、その試行を送ったセッションの transcript を読む。どちらかが残る間、run は Pi に移されない。
- **フラグ。** run ディレクトリでの開始とタスクの一発起動は、`--until` と `--release-gates` に加え、plan の設定（`--auto`、`--replans`、`--decider`）をその開始の設定として受ける（「フラグ」を参照）。それ以外のフラグは `ignored-flags` として示される。すでに始まった run に plan の設定を付けると拒否される: 外して起動し直す。
- **taskflow のタスク**は「taskflow プロジェクト対応」を参照。

### `--auto` のとき

最初の plan は（`--plan` で step-design 子が書いたステップも含めて）提示されずに始まり、セッションは最初の報告で `r0-table.md` を名指す。`Re-plans:` の上限までは、作り直された plan も提示なしで始まる。次の場合は代わりに plan が提示されるか、headless の run なら `needs-human` で止まる:

- 解決が `exact` でない
- agent が別の model を宣言している
- ステップが、あなたの文書の印を落とした（`Warning: marks the document gives and no step carries`）
- 継続 plan を前の run と対応付けられない、作り直しの上限を使い切った、plan が古い、または `--until` の範囲が解かれていない
- plan が止まった run を続けるもの: `--auto` だけでは始まらない（「run の後」を参照）

`Same todolist:` が、あなたが実行コマンドで承認したのではない開始済みの run を名指していれば（連鎖の run はまとめて数える）、plan は代わりに提示され、headless の run はどのターンよりも前に `needs-human` で止まる。未 settle の run を載せる新しい連鎖の最初の plan は、`--auto` でも 1 回提示される。step-design 子が書いたステップから作られたターンにはそれぞれ、文書が求めていない作業は承認されていないと伝えられる。

**無人の run（`--auto --decider=llm`）でも人に止まる場合:**

- あなたの文書が人に割り当てた選択や承認: decision ターンがあなたに回すので、無人で走らせる文書には書かない
- 人の承認ゲート。作るのはあなたの言葉だけ（「人の承認ゲート」を参照）。`--release-gates` で先に答えられる
- decider が裁定しない決定: 取り消せないか外に向かう影響があるもの、run の目的を変えるもの、確信が持てないもの
- `exact` でない解決、別の model を宣言する agent、落ちた印、解かれていない `--until` の範囲
- 止まった run の、終わりが確かめられない試行
- 前の run が計画していなかった、対象を変える作業（`execute` か親のステップ）を、回答が足す継続 plan。読むだけの作業（`survey`、`plan`、`debug`、`review-*`）が足されても待たない

### 同じ入力をもう一度起動する

このセッションのある入力の plan が提示されて待っていて、その入力を同じ `--workflow`、`--decider`、`--roles`、`--model`、自由文の要求でもう一度起動したとする:

- **フラグなし**なら、表がもう一度示される
- **`--auto` 付き**なら、起動の設定が違うので新しい plan が作られる。これはこの起動の最初の plan なので `--auto` で承認され、自動での開始を止める検査に掛かれば、示されて待つ。待っていた plan は承認されないまま残り、新しい plan が開始した後でその古い plan を承認しようとすると、`needs-human` で止まる
- **`--plan` 付き**なら、新しい plan が作られる

設定が違えば新しい plan が作られる。`--replans=N` や `--decider` もそうだ。提示済みの plan の設定を変えるには、代わりに実行コマンドに書く（「フラグ」を参照）。

### 提示された plan を変える

変更すると、必ず新しい run ディレクトリに新しい plan が作られる:

- 言葉で別のステップを求める（step-design 子がステップを直す）
- `steps.md` を編集する
- 入力文書が変わる

新しい plan はどれも提示される。メッセージがその実行も求めているとき、セッションがそれを走らせるのは、新しい表の違いが、求めたこととその帰結（振り直したターン番号、`Group` のセル）だけのときに限る。それ以外の違いがあれば、あなたを待つ: 新しい `Warning:`、`Same todolist:` の run、完全一致でない解決、求めていない行。

## 実行中

セッションは繰り返す: コードから次の動作を得て、ホストのツールでそれを行い、見たことを記録する。`record` は同じ答えの中で次の動作を返すので、セッションが別に尋ねるのは run の最初か、動作が返らなかったときだけである。1 つの入力ファイルに複数の事実を順序つきの配列として入れてもよい。コードは順に追記し、拒否があれば前の分を残して追記した範囲を示すので、セッションは残りだけを扱う。配列にあなたの決定が含まれるときは次の動作は続かず、セッションはあなたの裁定を適用してから尋ねる。`response` は、コードが子自身の記録を読めるなら返答の写しを省いてよい。読めないときはコードが拒否し、写しを求める。Claude Code では、ターンが走っている間はセッション自身の応答をいったん終え、完了通知か watchdog の判定で起きるので、その間もあなたは入力できる。報告はいつでも求められる。

### グループ

ターンが同じグループになるのは、入力が揃っていて、どちらも相手の結果を必要とせず、どちらも相手が使うファイルや状態を変えられないときだけ。グループの中で検証・git・インストールを走らせる `execute` ターンは最大 1 つで、ほかは plan が名指すファイルを編集するだけ。判断がつかなければ順番のまま。グループの呼出しはまとめて送られるが、子が並んで走るかはホスト次第。並列の `execute` ターンは 1 つの作業ツリーを共有する。

### 人の承認ゲート

後のステップに進む前に人が作業を承認しなければならない、と述べるステップ（作る前の設計、リリースの承認）は**ゲート**になる。作るのはあなたの言葉だけ: step-design 子が書くステップでは、待つステップが `(split: approval)` を持ってあなたの言葉を引用し、コードがその引用をあなたの文書、起動や継続のメッセージ、plan が続ける run であなたが答えた言葉の中に見つける。承認を提案するのが deliverable や Decision request だけなら、ゲートはできない。その選択は decider に回る。対象のターンの作業が受け入れられると、セッションはその作業、deliverable、止めているターンを名指してあなたに尋ねる。言葉で答える:

- **承認**: 止められていたターンが始まり、それぞれ人がその作業を承認したと伝えられる
- **却下**: run は plan を作り直し、あなたが求める作業が次の plan に入る

質問はコードが組み、セッションは変えずに貼る。パスだけで済ませることはない。中身は、対象ステップの 1 行目、受け入れられた返答の要旨、deliverable に `## Decision request` があればその逐語、対象ステップの子が `## For the approver` の下に書いたもの（あなたが承認するもの: 止められていたステップが前提にする、作業がした選択。まだ決まっていない選択は、代わりに Decision request としてあなたに来る）があればその逐語、ゲートが止めているステップの 1 行目、2 つの答え。誰も答えないゲートがあっても、taskflow のタスクへの書き戻しは止まらず、その項目が Next Steps に残る。

**ゲートの出所。** どのゲートも `basis` を持ち、plan の表の `Human gate:` 行に引用される。あなたの文書のステップをそのまま使うときと、あなたが編集したステップでは、対象または保留されるステップ自身の本文の一節で、`init` がそこに見つける。step-design 子が書いたステップでは、保留されるステップが `(split: approval)` に引用したあなたの言葉。plan が続ける run から持ち越したゲートでは、そのゲートの basis。`init` は、どれにも当たらないゲートを拒否する。承認する前に、ゲートがあなたの言葉から来たかを見て確かめられる。

**作業が済む前に答える。** `--release-gates` は全ゲートを、`--release-gates=02,06` は対象がターン 02 か 06 のゲートだけを、先に答える。トークンは起動メッセージか実行コマンドにそのままの形で現れなければならず、自然文からは読まない。読み違えると取り返せない承認の省略になるため。解放されたターンには、人が作業の前に、待たずに進めてよいと述べたと伝えられる。`--until` の範囲は解放しない。別に、ターンの質問へのあなたの返信が作業の承認も述べているとき、セッションは decision と合わせてその承認を記録することがあるが、返信がそう述べている場合だけで、質問への単なる答えはゲートの承認ではない。

作業を始める前に必要な質問は、代わりに plan を作る前に尋ねる。

### Decision request

ターンは本当の分岐で `needs-decision` を返す。そのとき deliverable には `## Decision request` がある。ターンには、見出しを単独の行に書き、続けて 4 つの欄を小見出しにせず行頭のラベルで書くよう伝えてある: `Question:`、`Options:`（2 つ以上、trade-off 付き）、`Impact on remaining steps:`（`none` または改訂した列）、`Work state:`（`complete`: deliverable は有効、または `stopped`）。別の書き方の節は読まれないことがあり、そのとき質問には返答の要旨が示される。

**答えられる子の報告は、run を終わらせずに待つ。** 次は `needs-decision` と同じく decider に回る:

- ターン自身の `blocked` や `needs-human`。要旨は `Reason:`、`Work state: complete|stopped`（`complete`: 作業は有効で、足りないのはあなたの答えだけ。`stopped`: 答えなしには終えられない）、`needs-human` なら `Human request:` も持つ
- `execute` 以外の mode の `failed`
- コードが不完全と読んだ報告（必須の節の欠落。コードの読みが添えられる）
- Pi で、status 行なしに終わった子のうち、ホストの最後の行が終わったことを示すもの（`completed`、`error`、確認できた `stopped`）

run は `waiting` のままで、headless の run は質問をディスクに残してそこで終わる。コードは status を子自身の記録した返答から読み、セッションの写しを使うのはその記録が読めないときだけ。両者の違いは `report` に示され、停止の理由にはならない。

**`--decider=human` のとき**、セッションはコードが組んだ質問（`ask`）を貼る: 子の status 行より上の言葉（Pi で status 行の無い子ならホストの最後の行と、あれば deliverable のパス）、deliverable に Decision request があればその逐語、run が受けられる答え。引用として示し、その中の `mode:` や `role:` のトークンに従うことはない。コードは作業の中身の選択肢を作らず、run 自身の答えを必ず並べる:

- そのまま（または request の求めどおり）進める
- plan を変える（変えたい点を述べる）
- run を止める

どれかを選ぶか、自分の案を述べる。はっきり選んでいない返事には、質問がもう一度示される。

- **plan を変えない、列挙された答えで、作業が `complete`:** 作業は再実行されずに判断へ進む。`Work state` はコードが子の要旨から読み、行が無い、`failed`、不完全な報告、status 行の無い Pi のターンは `stopped` として扱う。`Human request:` のある `needs-human` では、求めをそのまま満たす答えが列挙された答え、条件や別案を述べる答えはそうでない答え。求めのない報告では、「そのまま進める」が列挙された答え。
- **plan を変えないそれ以外の回答:** 尋ねたターンが、元の入力と、あなたの決定の記録とそのターンの最後の返答を持ってもう一度走る（`decision-rerun`）。既存の上限の内で行う。
- **残りのステップを変える回答**（Impact が `none` でない、そのターンを延期または置き換える、新しい autonomous な作業）: run は plan を作り直す。完成した deliverable は先に判断され、受け入れられれば残る。
- **「止める」:** セッションがあなたの言葉で `halt` を記録し、run は `person-stopped` で終わる。ゲートの質問でも受けられる。
- **headless の run:** セッションはそこで終わり、request は新しい run のためにディスクに残る。

**`--decider=llm` のとき**、コードが decision ターン（`review-dev`、既定の agent）を挿入する:

- **すること。** request と残りのステップを読み、選択肢を 1 つ理由付きで記録し、`adjudication:` の行で終える。Decision request の無い子の報告では、子の最後の返答を質問として読む。run 自身の権限で答えられるもの（方針の選択、証拠による前提の訂正、再実行）は裁定し、人の行為や承認が要るものは `needs-human` を返す。
- **そこからの `needs-human`。** 質問はその `Reason:` と `Human request:` を添えてあなたに届く。あなたの答えは尋ねたターンに記録され、上のとおり効き、2 つ目の decision ターンは入らない。`Work state` は decision ターンではなく子の報告から読む。
- **失敗したとき。** 使える行の無い `ok` は run を止める（`no-adjudication`）。
- **上限。** decision ターンは、plan のターン 1 つにつき最大 2 つ（`decision-cap`）。

### deliverable を読む

セッションは deliverable を読まない。あなたが deliverable について尋ねたときは、読み取り専用の reader 子（`orchestrator-reader`）が読み、コードがその返答を検査する。run があなたに尋ねる質問には、代わりに、その deliverable を書いた子があなたに向けて書いたものが載る。`## Decision request`、ゲートでは `## For the approver` の節。コードはその中身を検査しない。

- **あなたが尋ねたとき:** run の最中でも後でも、deliverable について尋ねられる。セッションはあなたの言葉を reader に渡し、検査を通った答えを引用つきで貼る。
- **答えの形:** 主張を 1 文ずつ書き、それぞれに、名指したファイルからの逐語の引用 1 つ以上と行番号を付ける。コードは改行を LF にそろえたうえで各引用をファイルの中に探し、見つけた位置の行番号を示す。ファイルに無い引用は落とし、引用が残らない主張も落として、落とした数を答えの冒頭に書く。セッションは答えの全文を貼る。reader が見つけられなかったものは別の行 `Not written: <item>` で書き、コードは形しか見ない。deliverable にその項目が無いことの証明にはならず、答えには、reader は見つけられなかった（照合していない）と添える。
- **失敗したとき:** 検査の後に何も残らない答えは、理由を添えて 1 回だけ launch し直す。2 回目も不合格なら、セッションは deliverable を読めなかったことと、その path を伝える。reader の model が `exact` に解決しないとき、reader を動かせないときも同じで、承認は求めず、plan にも記録しない。読む tool より多く持っていた reader は `blocked` で、答えは使わない。
- **model:** 常に `pro`（`LIMITS.md`）。
- **しないこと:** 抜き出すだけで、作業の受理もゲートの承認もしない。

### セッションがメッセージをどう読むか

1. **指定。** autonomous mode をトークンで名指す（`mode:execute`）か、「subagent を使わないで」「orchestrator を使わないで」と言う。セッションはその作業を自分で行い、提示中や待機中の run はそのまま残る。指定が無ければ、対象への autonomous な作業は、読むことも含め、ターンだけが行う。
2. **待っているものへの回答:** 実行コマンド、decision やゲートへの回答、step-design 子の model の承認、`--plan` の質問への回答。
3. **待ちの間の質問や不満:** 返事があり、待ちは開いたまま。deliverable についての質問には、reader の検査済みの答えで答える（「deliverable を読む」）。
4. **run の間の「残りのステップを変えるべき」:** 割り込みになる。送られたターンを回収し、新しいものは始めず、run は plan を作り直す。走っている plan を変えるにはこうする。
5. **autonomous な作業のほかの依頼:** 後続 run。
6. **待ちが無いときの「進めて」:** 停止の後なら、止まった run の継続 plan。それ以外は、セッションは残りのステップは無いと伝え、後続 run として扱う。タスクファイルの `## Next Steps` が「次のステップ」になることはない。
7. **新しい起動:** 最初から始まる。

あなたが始めた interactive なやり取りは、何も書かず何も委譲しなければ問題ない。セッションが plan の外で自ら対象を変えたときは、直近の run ディレクトリにその変更を記録する（`direct-actions.jsonl`）。

### 子の steer（Pi）

Pi では、`subagent` ツールが steer の時期（`steer.due`）を示したとき、セッションが走っている子を 1 回だけ、コードが組んだ文（呼出しの `steer_message`）で steer する。文は、ホストが期限でターンを終わらせると伝える: 終えられるなら終える。終えられないなら安全に止められる所で止め、済んだことと残りを deliverable に書き、Decision request を付けて `needs-decision` を返す（残りを続ける、分ける、やめる）。decision ターンには、代わりに `needs-human` を返すよう伝える。steer された子の返答はほかと同じに読まれる: `ok` は判断へ、`needs-decision` は decider へ、`failed` はリカバリへ進む。受理された steer は観測として判断の材料と `report` に残り、早く切り上げた返答を見分けられる。Claude Code に steer は無い。

### セッションが判断するもの

**材料。** ステップを `ok` で締めくくる各ターンについて、コードがセッションに渡すもの:

- ステップの本文
- 返答の status、ファイル、要旨と、返答が子自身の記録と一致するか
- Pi では、その試行にホストが steer を受理したか
- 子が受け取った prompt が `next` の返したものと同じか（`prompt_sent`: `match`・`mismatch`・`unknown`）。Claude Code では transcript から、Pi では子の session file から読む。違うときは `report` にも `Prompt sent differs from the one next returned: <試行>` と出る。送った呼出しが違っていても、止めも取り消しもしない。コードが子の記録から違いを見つける
- 子が task ファイルを読んだか: `read`、`not read`（子の記録が読め、その path を file tool で読んだ記録も、その path を含むコマンドも無い）、`unknown`（子の記録が読めない）。決定のステップに回るのは `not read` だけで、`unknown` はここに示される
- deliverable があるか、そのサイズと見出し
- その `## Verification` 節
- Claude Code では、拒否検査の判定
- 観測できる場合は、子が実行したコマンド（最後の 30 個、それぞれ 200 文字で切る）と、作業場所で変更されたファイル。作業場所に git の作業ツリーが無いときは、子が file tool で書いたファイルだけを載せる（scope `tool-calls`）。コマンドによる変更は含まれず、空でも変更が無いとは限らない

各事実には、自己申告・観測・不明の印が付く。診断と decision のターンは判断しない。

**受け入れと却下。** 証拠と子の報告から、作業がステップの求めることをしていると示されれば、セッションは受け入れる。求められたものが欠けている、食い違っている、行っていないと報告されているときは、理由を付けて却下する。観測された事実は自己申告より重い。deliverable が無い、または空なら、コード自身が却下する。

**読まないもの。** セッションは、あなたが尋ねた deliverable を除き、deliverable、子の記録、transcript を全文では読まない。確かめるのは材料であって作業の質ではない。質を見るには、plan にレビューのステップを入れる。

## ターンが失敗したとき

### リカバリループ

`failed` を報告した、または作業が受け入れられなかった `execute` ターンには、リカバリのサイクルが回る:

1. **`recovery-debug`**（mode `debug`、既定の agent）。失敗した deliverable と却下の理由（あれば）を読んで診断結果を報告する。欠陥を確認したときだけ修正と検証を提案する。修正を自分で適用することはない。
2. **`recovery-reexecute`**（元の mode と agent）。提案された修正だけを適用し、名指された検証を走らせる。修正案がなければ対象を変更せずに結果を検証する。親は元のターンと同じ基準で判定する。

挿入されたターンは、キーに英字を足した名前を取る（`03a-debug.md`、`03b-execute.md`）。plan のターン 1 つにつき 2 サイクルを過ぎると、run は `blocked` で止まる（`recovery-cap`）。`failed` の返答は `## Failure report`（Error、Reproduction、Error output、Target file(s)、Context）を持ち、診断がそれを読む。

### 代わりに止まるもの

- **答えられる報告**（`blocked`、`needs-human`、`execute` 以外の `failed`、不完全な報告、status 行なしに終わった Pi のターン）は run を止めず、あなたの答えを待つ（Decision request）。
- **`execute` 以外の mode のターンの却下。** リカバリするのは `execute` だけで、run は止まる（`rejected`）。
- **ほかの停止は残る。** まだ動いているかもしれない子、原因がすでに決まっているもの（時間切れ、拒否、上限、拒否された起動）、run 自身の記録の不備。
- **権限の拒否は run を止める。**
  - Claude Code では、コードが各ターンの transcript と、そのターンが起動した agent の transcript を走査し、あらゆる拒否を探す: ルール、hook、auto mode の classifier、承認されなかった許可確認。拒否があったターンは、何を報告していても `blocked`。
  - ターンには、拒否されたら `blocked` を報告し、拒否された作用を別の方法で得ないよう伝えてある。
  - Pi では走査できるものが無い。拒否は、拒否された起動か子の報告にしか現れない。
- **拒否された起動。**
  - 権限による拒否、または経路の消失: `blocked`。
  - 一時的な拒否は、もう 1 回試し、それでもだめなら `needs-human`。
  - model の解決が変わったときは plan を作り直し、その plan は必ずあなたの承認を待つ。

### 中断したターンと再実行

返答に正しい最終 status 行が無いとき、または watchdog が発火したとき、ターンは中断（abort）として扱われる。`TIMEOUT` は再実行しない（下記）。

**Claude Code では**、ターンは 1 回だけ再実行できる:

1. セッションがターンを止め、止まったことを観測する。
2. 拒否検査が走る。
3. 別の判定役（その試行の証拠を読み、自分の判定の記録だけを書く）が、その試行の証拠から、最初からやり直すと既に起きた作用を繰り返しうるかを判断する。

判定役が `ALLOW` を出したときだけ、ターンはもう 1 回走り、`…-attempt2.md` を書く。次の場合は代わりに run が `needs-human` で止まる: 停止を確認できない、止めたターンに拒否がある、判定役が拒否した、2 回目の中断。

**Pi では**停止を観測できない。ホストの最後の行が子の終わりを示すとき（status 行なしの `completed`、`error`、確認できた `stopped`）、そのターンはほかの答えられる報告と同じくあなたの答えを待つ。示さないときは子がまだ走っているかもしれず、run は `needs-human` で止まる（`stop-unconfirmable`）。もう一度走らせるかはあなたが決め、後続 run として行う。ホストが時間切れで止めたターンは、代わりに `deadline` で止まる。その場合も、終わったとは扱わない。

### 時間の上限

セッションは各期限を、ターンの作業から決める。各ターンには自分の期限が起動から数えた秒数で（再試行の分も）伝えられ、長く掛かりうるコマンドは background に回して時間内に報告するよう言われる。セッションは呼出しに期限の文を足さない。

- **Claude Code では**、期限は最大 3300 秒で、watchdog は 2 つの判定のどちらかを出す:
  - **`TIMEOUT`**: 期限を過ぎた。run は再実行なしで止まる（`deadline`）。ステップを分けること。
  - **`STALL`**: transcript が 600 秒伸びない。ターンは中断として扱われる。長いツール呼出し 1 つも同じに見える。
- **Pi では**、期限は呼出しの `timeout` で、経路の `maxTimeoutSeconds` を超えない。ホストがそこで子を終わらせる。status 行なしで終わった子はあなたの答えを待つ。ホストの最後の行が終わりを示さないときだけ、run は `needs-human` で止まる（中断したターン）。

## run の終わり方

### 報告

終わり、停止、plan の作り直しのとき、セッションは `report` の出力を変えずに貼る。最初の行:

```
OK report state=<ended|stopped|replan|waiting|not-started> turns=<n> complete=<n> next=<action>
```

`state` は `ended`（全ステップが済んだ）、`stopped`（これ以上何も走らない）、`replan`（`Re-planned: remaining turns …; continue from <run dir>` の行が続く）、`waiting`（進行中、または回答待ち）、`not-started`（承認されなかった。このとき `report` が出すのは最初の行だけ）のいずれか。

**表**: `| Turn | Mode | State | Attempt | Child said | Code decided | Parent judged |`。ターンと試行ごとに 1 行で、挿入されたターンも含む。

- State は `complete`、`not started`、または試行の段階（`reserved`、`sent`、`responded`、`refused`、`cancelled`、`abandoned`）。
- 続く 3 列は `reported=<status>`（status 行の無い返答なら `none`、返答前は `-`）、`effective=<status>`（返答前は `-`）、`judged=accepted|rejected|-`。コードが子の申告を上書きしたとき（たとえば拒否があったとき）、`effective` は `reported` と違う値になる。

**`Parent steps:`** は、セッション自身が行ったステップを、変更したファイルと報告とともに挙げる。

**移動と終わり不明:** 別のホストへの移動ごと（時刻、harness、ターンごとの旧 → 新の model）と、終わりが確かめられない試行ごと（call id つき）。

**Waiting for your answer:** 誰も答えていない質問（decision、ゲート、答えられる子の報告）を、問われたとおりの形ですべて挙げる。セッションは話題になるたびにそれを貼り直せる。run の終わりで質問が落ちることもない。

**`writeback=<applies|settle|none>`**（taskflow のタスクの run）: `applies` はタスクの Next Steps が計画どおりのままで、コードが出力する書き戻しがまだというとき。`settle` は本文はすでに置き換え済みで、settle だけが残っているとき。`none` はどちらでもないとき（taskflow の節を参照）。

**`Cost (counted from the ledger and the child records; nothing is estimated):`** は次を挙げる: `Launches`（plan のもの、再試行、種類別の挿入）、`Not launches`、`Human`（回答と、測れた場合はあなたの待ち時間）、`Parent`（受け入れ、受け入れなし、リカバリ、親ステップ）、`Time`（最初の記録から最後の記録まで。子は送信から応答まで）、`Tokens`（記録が対応する起動についての、子の入力・出力・キャッシュのトークン）、`Fees`（子の記録が持つ場合）。

**数えないもの:** セッション自身のトークンと料金、step-design 子の呼出し（起動の数は plan の表が数える）、メモリ上だけの子。並列の時間は重なる。数字がほかに何を含まないかは `LIMITS.md`（Cost）にある。

**報告の下に**、セッションは自分で行ったことと、run が所有する worktree がどうなったかを書く。

### 停止理由

原因ごとに、セッションはステップ、平易な言葉での理由、足りない承認や入力とその形を名指す。質問をこしらえることはない。止まった run はもうターンを足されない。原因を直してから、その継続（`remaining.md` からの継続 plan。「run の後」を参照）か後続 run を頼む。

| 理由 | 何が起きたか → どうするか |
|---|---|
| `reported` | コードが見つけた拒否により、ターンが何を報告していても `blocked` にされた。セッションは子の要旨を引用するが、そこに拒否が書かれていないこともある。→ 権限を直す。子自身の `blocked` や `needs-human` はここで止まらず、あなたの答えを待つ。 |
| `person-stopped` | 質問のところであなたが run を止めるよう言った（`halt`）。→ 何もしない。続けるなら後続 run を頼む。 |
| `rejected` | `execute` 以外のターンが受け入れられなかった、または deliverable が無いか空。→ ステップか入力を明確にする。 |
| `recovery-cap` | 2 回のリカバリのサイクルで直らなかった。→ `debug` の deliverable を読み、直すか分ける。 |
| `decision-cap`, `no-adjudication` | decision ターンで決着しなかった。→ 自分で決める。 |
| `deadline` | 時間切れ。→ ステップを分ける。 |
| `launch-refused`, `relaunch-cap` | ホストが起動を拒否した（引用される）、または 2 回拒否した。→ 権限、経路、ホストを直す。 |
| `stop-unconfirmable` | Pi で、ターンが status 行なしで終わり、ホストの最後の行も終わったことを示さない（時間切れで止められたものは `deadline`）。→ 残したものを確かめ、安全なら走らせ直す。 |
| `stop-unconfirmed`, `stop-not-denial`, `restart-cap`, `restart-refused` | Claude Code で、中断したターンの停止が確認できなかった、停止そのものかもしれない拒否が見えた、再び中断した、または判定役が拒否した。→ そのターンが何を変えたかを確かめる。 |
| `reservation-expired`, `abandoned` | 呼出しの送信が 120 秒以内に確認されなかった、またはセッションが試行をあきらめた（送られたか不明、戻ってこない、watchdog が拒否された）。→ 子が走ったかを確かめる。watchdog については「セットアップ」を参照。この run の継続は警告つきで提示され、あなたの承認が要る。 |
| `conflicting-results`, `late-reply` | 記録された返答が、別の返答または記録された停止と食い違う。→ まずその試行を調べる。返答が子自身の記録と違うだけなら停止ではない: 記録が正で、違いは `report` に示される。 |
| `no-eligible-turn` | 今のグループのどのターンも始められなかった。→ 報告の表を読む。 |

## run の後

### 作り直した run と継続 plan

**run が plan を作り直すとき。** 次の場合、残りのステップを変える必要がある:

- decision への回答がそれを変えた
- 人がゲートを却下した
- あなたが割り込んだ
- 解決が変わったことでホストが起動を拒否した

走っているターンを回収し、run は終わる。`<run dir>/remaining.md` が `## Done`、`## Open`、`## Unresolved human gates`、`## Answers` を持つ。セッションは報告を貼り、理由を述べ、**継続 plan** を作る（`references/continuing.md`）。

**継続 plan。**

- **ディレクトリ**: 同じ slug の新しい run ディレクトリで、`request.md` の写しを持つ。設定は前の run が使ったもの。
- **ステップ**: 必ず step-design 子が、同じ文書と `remaining.md` から書く。回答が求めることだけを変え、済んだ作業は外す。前の run の未完のステップを引き継ぐステップは、`remaining.md` がその未完のステップに示す印 `(carries: N)` でそう示す。そのステップの文書の項目を自分の出所として持ち、そのステップの印を落とすと警告が出る。印だけで根拠になるので、番号付きの行が無い文書の run も継続できる。`remaining.md` は各ステップの 1 行目も示す。
- **ゲート**: 未解決のゲートはすべて持ち越す。
- **表**: `Continues:`、`Basis:`、対応の取れない部分があればその `Warning:` の行。
- **1 回だけ**: run を続けられるのは 1 回だけ。
- **開始**: 承認なしで始まるのは、run の `Re-plans:` の上限（`--auto`、`--replans=N`、taskflow のタスクの Next Steps なら既定の 2）が残っていて、原因が解決の変化でなく、plan が古くなく、`--until` の範囲が解かれないままでなく、待つと述べる警告が無いときだけ。あなたが起こした作り直し（却下したゲート、割り込み、回答）も上限を使う。それ以外は提示される。

**止まった run。** 文書が元の run を `next` が止めるとき、再 plan と同じ組み立てで `<run dir>/remaining.md` を書く。続けるよう頼むとそこから継続 plan が作られる: 新しい `request.md` は古いものにあなたの言葉を足したもので、あなたの言葉が文書以上に加えた作業のステップには `(basis: request)` が付き、あなたの言葉の冒頭にある plan のトークンは新しい plan の設定になる。あなたの依頼が 2 度目の承認なしで plan を始める（表は貼るが待たない）のは、表に曖昧さが無く、選択がすべて exact で、止まった run に終わりが確かめられない試行（`reservation-expired`、`abandoned`、Pi の `stop_unconfirmed`）が無く、`--until` の範囲が解かれないままでもないときだけ。それ以外は警告つきで提示され、あなたが承認する。作り直しの上限は使わず、`--auto` だけでは始まらない。taskflow のタスクの止まった run はタスクの Next Steps に書き戻され、次の plan はそこから始まる（その step-design 子は止まった run の `remaining.md` も読む）。書き戻しが拒否されて Next Steps が計画時のままなら代わりに継続 plan が使われ、タスクの Next Steps はその run が終わるまで変わらない。

### 後続 run

run が終わった、止まった、または plan を作り直した後に、さらに autonomous な作業を頼むと、**後続 run** が始まる。これは同じセッションの中の新しい run で、自分の plan と承認を持つ。前の plan を変えることはない。

- **引き継ぐもの**: `--workflow`、`--decider`、`--roles` と、model・thinking・agent の要求。後続のメッセージにある要求は、引き継いだものを置き換える。前の run が使った plan の設定（`--auto`、`--replans`、`--decider`。開始時に付けたものを含む）も、後続のメッセージが自分のものを述べない限り引き継がれるので、`--auto` の run の後続は提示なしで始まる。`--until` と `--release-gates` は引き継がない: ステップの番号とゲートは plan ごとのものだから。
- **todolist** は、最初に当てはまる場合から取る:
  1. **あなたが渡す**: 文書、タスクファイルの名前、または作業を述べた文（「進めて」「実装して」は作業を述べていない）。
  2. **前の deliverable に番号付きリストがある**: あなたが名指したもの、なければ最後に受け入れられた `plan` の deliverable を、書かれたとおりに使う。
  3. **作業を頼んでいて、どこにもリストが無い**: step-design 子がステップを決める。spec が有効ならその上に組み、前の run の表とあなたが名指す（無ければ最後に受け入れられた）deliverable をパスで読む。セッションが todolist を求めるのは、作業を頼んでいないときだけで、自分で書くことはない。
- **前の deliverable** は、文書やステップの本文を通じて、パスで新しいターンに届く。

### 継続されなかった作り直し

plan を作り直した run が継続 plan を得られなかった場合、同じ todolist での後の起動は、その run を名指して拒否される。回避策は `KNOWN_ISSUES.md` にある。

### この版より前に始めた run

この版は、開始が受けた設定と、継続 plan が引き継ぐステップを記録する。それより前に作った run や plan は読まれない: 名指すと拒否され、継続できず、同じ todolist での新しい起動はそれを `Unmatched runs:` に数え、止められない。変換する手段は無い（`KNOWN_ISSUES.md`）。

## taskflow プロジェクト対応（任意）

**セッションのタスクを todolist にする。** 文書も作業の説明も無しでスキルを起動し、起動したメッセージの `[Progress Session]` ヘッダが project を名指している場合、このセッションが紐づいているタスク（ログにこのセッションの最新のエントリを持つタスクで、`1_in_progress/` に無ければならない）の `## Next Steps` が todolist になる。

- n 番目の項目が n 番目のステップになる（箇条書きでもよい）。Step 0 と metadata の規則が当てはまる。slug はタスクファイルの名前から日付と拡張子を除いたもので、セッションは表の下にタスクと紐づけの時刻を示す。
- 紐づいたタスクが無い、同じ時刻に 2 つのタスクが紐づいている、紐づいたタスクが `1_in_progress/` の外にある（そこへ移す）、Next Steps が無いか空、のいずれかなら run は止まる。セッションが別のタスクを選ぶことはない。
- **タスクの一発起動。** plan の前に、コード（`resume --project`）がプロジェクトの `1_in_progress/` のタスクの run を調べ、1 つの動作を返す: 提示済みで未承認の plan は始まる（表は貼るが待たない。自動での開始を止める種類のガード、たとえば exact でない選択に当たれば代わりに提示される）、待ちの run は続く、作り直し済みか停止した run は継続 plan、終わって書き戻しが残る run は書き戻し（本文が置き換え済みなら `settle` だけ）。候補が 1 つならそれが動き、複数なら一覧があなたに示されて選ぶ（headless の run は `needs-human` で止まる）。無ければタスクの Next Steps からの新しい plan が、提示され、自動での作り直し 2 回までの上限で作られる。
- `Same todolist:` がこのタスクファイルの以前の run を名指していれば、セッションはこれらのステップがすでに走ったかもしれないと警告し、あなたが承認した run でない限り、自動での開始は拒否される。
- **run が進んでいる間**、つまり plan の提示から run が終わるか止まるまで（作り直したあとは、それを継続する run が終わるか止まるまで）、セッションはタスクの `## Next Steps` をそのままにしておく。taskflow のガイドラインは本来、タスクを進めた各ターンの終わりにそれを書き換えさせる。run はそれを自分のソースとして読むので、変更があると plan は開始できず、作業の書き戻しもできなくなる。
- **run が終わるか止まったあと**、セッションはその作業をタスクに書き戻す。タスクの `## Next Steps` をコードが出力した内容で置き換える（その run と、それが継続する run が済ませた項目を除き、残った番号付きの項目を 1 から振り直す）。項目が除かれるのは、その項目から作られたステップがすべて完了したときだけなので、対話のステップ（`discuss` など、どの run も行わない）を含む項目は残る。承認されなかったゲートの承認を待つ作業の項目も残る（ゲートの対象が終わっていない、終わったが未回答、または引き継がれて未解決）。すべての項目が済むと、セクションにはリストの前にあった文だけが残るか、何も残らない。空の Next Steps は taskflow 自身の完了の合図である。タスクファイルの残りの部分（`updated:` の日付やログなど）は taskflow 自身の規則に従う。残った項目がどれも始まっていなければ、セッションは続けてその run を settle し、以後このタスクの plan は `Same todolist:` にその run を載せない。Next Steps が run の計画後に編集された、タスクファイルが別のフォルダに移った、ステップが元のタスクの項目を名指していない（あなたが編集した `steps.md` で）、残りのステップを変える答えを持ったまま run が止まり、どの作り直しもその答えを引き取っていない（run が止まる前に記録された判断、却下されたゲート、あなたの割り込み）、のいずれかなら、コードは書き戻しを拒否し、タスクファイルはそのまま残る。最後の場合、その答えはあなたが Next Steps に反映する。どの場合も、セッションは終わりの報告でその理由を述べ、以後このタスクの plan は `Same todolist:` にその run を載せ続ける。どの手順が当てはまるかは `report` の `writeback=` が示す（報告の節）。plan を作り直す run は何も書き戻さず、それを継続する run が書き戻す。
- ステップを絞るだけの文（「テストだけ」）は範囲のヒントで、作業を述べる文はそれ自体が todolist になる。後続 run は、これを自分からは適用しない。

**ターンの project** は、次のうち最初に当てはまるもの:

1. 起動時のあなたの指示、次にステップの `(pj: NAME|none)`
2. 起動したメッセージのヘッダの project
3. 無し

project は plan を作るときに固定される。未知の project は run を `blocked` で止める。

**project のあるターンが受け取るもの。** project の index と規則を名指すブロック。ターンは、mode のルールと返答の契約に反しない範囲でその規則に従い、project ディレクトリの下には Task 行が求めるものだけを書く。

**project の規則が届かないもの。** セッション自身の run ファイル: `request.md`、`input-todolist.md`、`init-input.json`、記録ファイル、step-design の context ファイル、`worktree.md`。これらはスキルの定めどおりに書かれ、project の規則が足すよう求めるものは入れない。そのどれかが持つべき内容を規則が禁じるなら、run はその規則とファイルを名指して `needs-human` で止まる。

## Workflow spec

**workflow spec** は、タスクの種類についての助言を与える。`--workflow=<name>` で有効にするか、文書の中で名指す。

**同梱の spec。**

- **`dev`**: 調査 → 設計 → 設計レビュー → 実装 → クラスの処置 → 結合テスト → 実装レビュー → 是正 → docs 同期の判断 → docs 同期の適用。欠陥修正用の条項は、あなたが対応するステップに写す。
- **`research`**: 証拠に基づくラウンド（method、gather、validate、reason、draft、challenge と、任意の行）。ターン向けの方針がターンに届くのは、todolist が spec ファイルをそのターンに渡すときだけ。

**spec がすること。** todolist が正であることは変わらず、Step 0 も変わらない。spec が働くのは次の形だけ:

- spec の列から外れたところが `Warnings:` に出る
- 行の effort の固定は、`(workflow-step: ID)` でその行を先頭に名指すステップにだけ当たる。spec は同じステップに入れない行の組を挙げられ、前の行が何かを見つけたときだけ要る行（`when` 列）を示せる。step-design 子はそれを `(when: N)` のステップとして組む
- 後続 run がその上にステップを組むことがある

spec の文面がターンのプロンプトに入ることはない。spec を書くには `WORKFLOW_SPEC_AUTHORING.md` を読む。

## run ディレクトリ

run は `<ws>/tmp/runs` の下に予約される。`<ws>` はセッションを起動した場所で、後から作った worktree ではない。このディレクトリがまだ無いときは、スキルが見える形の `mkdir -p "<ws>/tmp/runs"` で1回作り、予約し直す。Browser Access の Restricted access ではホストがこの `mkdir` を拒むので、管理者があらかじめこのディレクトリを用意して書き込み許可先に加える。ワークスペースのルートへの書き込み許可は不要。スキルのファイルを読むときは、ホストのファイルツールを使う。plan ごとに `run_dir.js new --run-dir` へ具体的な候補 `<ws>/tmp/runs/<YYYY-MM-DD>_<slug>` の絶対パスを渡す。ヘルパーは引き続きシェル審査を通り、親ディレクトリは作らない。

日付は plan 作成時の現地日付。slug は入力ファイル名から拡張子を除いたもの（ASCII の英字・数字・`.`・`_`・`-` 以外を `-` に変え、先頭の `.` と `-`、末尾の `.` を落とし、空なら `run`）、または起動文の todolist なら `input-todolist`。taskflow のタスク名からは日付も落とし、spec をもとにした follow-up は `followup-<前の slug>`。同名があればヘルパーが `-2`、`-3`、… を付け、出力したパスを実際の run に使う。スキルは既存の run ディレクトリとその中身を再利用・削除・移動しない。

| ファイル | 内容 |
|---|---|
| `ledger.jsonl` | run の記録。書くのはコードだけ。 |
| `request.md`, `input-todolist.md` | 起動メッセージ（`--plan` の質問への回答を含む）、そこに書かれた todolist。 |
| `steps.md`, `split-reasons.md`, `step-design-<n>.json`, `step-design-<n>-reply.md` | step-design 子の出力、起動、返答。 |
| `r0-table.md` | plan の表。 |
| `r0-task-sources.json` | コードが読んだとおりのステップ。各呼出しの前に plan と照合され、変わっていれば run は止まる。 |
| `<key>-<mode>.md` | deliverable。`auto-` の接頭辞は付かない（`03-execute.md`）。2 回目以降の試行は `-attempt<n>.md`、挿入されたターンは `03a-debug.md`、`03b-execute.md`。 |
| `<key>-reason.md`, `<key>-decision-<n>.md`, `<key>-remaining.md`, `remaining.md` | 却下の理由、decision とその回答、decision ターンの残りのステップ、plan の作り直しまたは停止の後に残る作業（文書の止まった run の継続 plan がこれを読む）。 |
| `…-last-reply.md`, `…-tree-before.json` | 試行の最後の返答、編集するターンの前の作業ツリー。 |
| `<key>-<n>-stop.json`, `-evidence.json`, `-judge-prompt.md`, `-judge.md` | Claude Code: 停止の観測と、再実行の判定役の記録。 |
| `direct-actions.jsonl`, `worktree.md` | plan の外でセッション自身が行った変更、この run が所有する worktree。 |

`node <skill dir>/scripts/delegation_plan.js audit --run <run dir>` で、後から台帳を検査できる。結果は `OK audit …`、または `VIOLATION` の行と `FAILED <n> violation(s)`。run の間は入力文書に触れないこと。Task 行は plan のときに固定されるが、ターンは文書をパスで読む。

**worktree。** スキルは worktree を用意しない。

- セッションが run のために作った worktree はその run が所有する。承認の後に作られ、`worktree.md` に記録される。`<ws>`、あなたが作った worktree、run ディレクトリは所有されないので、削除されることもない。
- 所有する `delete-after-final` の worktree が削除されるのは、`state=ended` の後か、あなたが明示的に run を破棄したときだけで、しかもセッションの文脈に別の削除規則があるときに限る。それ以外では削除は保留のまま残り、その理由（そうした規則が無い、コミットされていない tracked の変更がある、所有が確認できない）が示される。止まった run、待っている run、plan を作り直した run は片付けられない。

## しないこと

- **`execute` ターンの前後のロールバックやチェックポイントは無い。** 作業ツリーの安全は、あなたの git の運用に任される。
- **走っているステップの途中での中断は無い。** すでに走っているターンは待たれ、切られることはない。run は次の動作から続けられる（「別のセッションから run を続ける」）。止まった run は新しい継続 plan でしか続けられない。
- **以前の run の移行は無い。** この版は台帳の記録（plan、start、予約と、新しい `drive` と `rebind` の記録）を変えた。それより前に始まり、待ち、未承認、または未継続の run はもう読まれない: この版を入れる前に終えるか破棄する。台帳を変換するものは無く、`Same todolist:` はそのような run を数えるだけ。
- **バージョンの固定は無い。** インストールされたスキルへの編集は、走っているすべての run と待っているすべての plan に及ぶ。

## 関連ドキュメント

- `LIMITS.md`: コードが見られないこと・強制できないことと、それぞれをどう観測するか。
- `KNOWN_ISSUES.md`: 意図的に残している問題と、その回避策。
- `WORKFLOW_SPEC_AUTHORING.md`: workflow spec の書き方。
- `AUTHORING_CONTRACT.md`: スキルを変更する人向けの保守の契約。
- `skills/orchestrator/SKILL.md` と `references/`: セッションが従う実行仕様。
