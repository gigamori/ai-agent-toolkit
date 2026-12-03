# llm-wiki

**LLM が維持管理する wiki** を実現する Claude Code プラグイン。ソースを Markdown ページに ingest し、それらのページに接地して質問に答え、wiki グラフを lint する。プラグインは**不変エンジン**（D1）であり、ingest / query / lint の手続きと、per-wiki repo の初期化元となる wiki 契約の**スキーマテンプレート**を同梱する。wiki の契約自体は書き換えない。各 wiki は独立した per-wiki repo で、自身の schema / index / log / raw / pages を保持し、それらが co-evolve する。

[English README is here](README.md)

> **はじめての方へ** — まずは図解つきのタスク志向ガイド **[ユーザーガイド](USER_GUIDE_ja.md)** から。この README は全リファレンス（コマンド・設定・安全モデル・設計の根拠）です。

## これが解決する問題

メモや決定はチャット・コマンド出力・セッションログに散在する。llm-wiki はそれらを不変の `raw/` アーティファクトに正規化し、コードで強制される安全境界の下で LLM に wiki ページの執筆・更新を行わせる：untrusted なソース読取とページ書込を分離し、すべての書込を allowlist ゲートに通し、ingest 全体を単一のファイルジャーナル・トランザクションとして走らせる（失敗時は wiki を ingest 前の状態にロールバック）。

## インストール（Claude Code）

### plugin marketplace 経由（推奨）

```
/plugin marketplace add gigamori/ai-agent-toolkit
/plugin install llm-wiki@ai-agent-toolkit
```

### ローカル（開発・テスト）

```bash
claude --plugin-dir ./plugins/llm-wiki
```

プラグインの決定的エンジンは path-import される Python パッケージ（`llmwiki/`、install 不要）で、`bin/` 配下の 3 つの CLI entrypoint を `uv run` で起動して駆動する（各 entrypoint は PEP 723 で自身の依存を宣言する）：

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki <verb> ...        # dep-free: resolve-root scan-pages search file declare promote-check promote lint init marker-detect ingest-apply floor-check reindex reads
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest ... # duckdb:   ingest {begin|plan-fanout|finish|apply-finish|abort|enumerate|session-plan|project-batch|project-batch-cleanup|sweep-start|sweep-next}
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-view view --serve # markdown: ローカル HTML ビューア
```

commands / skills / agents はこれらの entrypoint を呼ぶだけの薄い shim。3 つの hook（`UserPromptSubmit`、`PreToolUse`、`Write|Edit` の `PostToolUse`）は entrypoint を起動せず `llmwiki.core` を直接 import し、4 つ目の sweep capture hook（`Agent|Task` の `PostToolUse`。「sweep の動き方」参照）は標準ライブラリだけを使う。dep-free な読取経路（`bin/llmwiki`）は `duckdb` も `markdown` も巻き込まない。プラグインのロードに別途 `init` ステップは不要。4 つの hook はすべてプラグインを有効化した時点で起動する。

## wiki の初期化

> **wiki はプロジェクトの記憶であって、プロジェクトそのものではない。** wiki はプロジェクトで分かったことや決めたことを置く場所で、プロジェクト自身のファイルは今の場所に置いたままにする。wiki は専用のディレクトリに作る（下の pj scope の `_projects/<project>/wiki/`、workspace scope の `<workspace-root>/_llm-wiki/`、または別のフォルダ）。作業はこれまでどおりプロジェクトのディレクトリで行えばよく、pj か workspace の scope にある wiki は自動で見つかる（それ以外の場所にある wiki は `--root <path>` を渡す）。作業中のプロジェクトのルートを wiki root にしない（そこで `/wiki-init` を実行しない）。wiki 自身のファイル（`SCHEMA.md`・`index.md`・`log.md`・`raw/`・`wiki/`）がプロジェクトのファイルと混ざり、同じ名前のプロジェクトのファイルは wiki の一部として扱われる — たとえば `index.md` は wiki が上書きし、`log.md` には wiki が追記する。

wiki は **`/wiki-init`** で初期化する。選択した scope に、wiki を**プレーンなディレクトリ**（git 非依存。エンジンは git を一切呼ばない）として作成する。scope は対話的に選ぶ：

- **taskflow 有効かつ project 割当あり** — **active pj**（`_projects/<project>/wiki/`）／ **workspace**（`<workspace-root>/_llm-wiki/`）／ **path 入力** から選ぶ。
- **taskflow 無効または project 未割当** — **project を選ぶ**（`$TASKFLOW_PROJECT_ROOTS`、無ければ `_projects/` を走査）／ **workspace** ／ **path 入力**。
- active 以外の project を対象にする場合は `--root <path>` を渡す（その project は選択肢には追加しない）。

```
/wiki-init                       # 対話的に scope を選択
/wiki-init --root ./path/to/wiki # 対象 root を明示し選択を省略
```

wiki はプレーンなディレクトリであり、エンジンは git を一切呼ばない。同梱の `<wiki-root>/.gitignore` は、あなた自身が wiki を versioning する場合に、周囲の親 repo が wiki の churn を追跡しないようにする。

wiki はプラグインの `templates/` から初期化される：

- `.llmwiki` — wiki **marker**（D8）：`{ version, schema: SCHEMA.md }`。その存在がディレクトリを wiki root として標識する。検出専用で config は持たない。
- `SCHEMA.md` — wiki **契約**：規約 prose ＋ `config` と `doc_type_profiles` を持つ YAML frontmatter（seed された 7 つの doc type と `transcript`、加えて必須の `default`）。`transcript` 項目はプラグイン自身が持つ transcript 記事の書き方の規則の写しなので、wiki 側で書き換えても何も変わらない。
- `index.md` — wiki のページのカタログ。エンジンが wiki に書くたび（`/wiki-file` を含む ingest、2 段の回答保存、`promote`）に作り直し、手で直した内容は置き換わる。両 tier のページを 1 ページ 1 行で持つ：パス、tier、題（ページの最初の `#` 見出し。無ければファイル名）、要旨（最初の段落の冒頭）。seed は行の無い表。
- `log.md` — append-only ログ seed。grep 解析可能な `## [YYYY-MM-DD] <op>|<provenance-or-origin> | <Title>` prefix 規約。
- `raw/` — 不変・redaction 済みのソースアーティファクト（id は content-hash。LLM は読むのみ）。redaction は Windows drive-letter パス・UNC パス・POSIX system/home root・`~/...` などローカルパスのパターンと secret 様トークンをマスクする。URL（`https://...`）やパスを伴わない裸の `~` はマスクされない。
- `wiki/` — LLM が執筆するページ。`wiki/` は source tier、`wiki/derived/` は未昇格の synthesis。

## active な wiki の解決

操作は active な wiki を**存在ベース**で上から解決する：**prompt `--root` > pj（`_projects/<project>/wiki/`）> workspace（`_llm-wiki/`）> CWD `.llmwiki` > child（`.llmwiki` を持つ直下の子ディレクトリがちょうど 1 つのときだけ）**。child scope は最後の手段で、深さ 1 限定・再帰なし：wiki フォルダの**親**を開いてしまう頻出の事故を救済する。marker 付きの子が 2 つ以上あれば曖昧なので、どれかを黙って選ばず解決しない（fail-closed）。pj scope は taskflow から一方向に読み、`$TASKFLOW_PROJECT_ROOTS` で解決する：marker hook（および `resolve-root --sid` CLI フラグ）がそのターンの `session_id` を渡すため、pj scope は **このセッション自身の** `_projects/_state/<session_id>.json` の `project` field**だけ**を読む — 別プロジェクトの 2 セッションを同時に走らせても互いの wiki を取り違えない。そのファイルが無い / 読めない / 使える `project` が無い場合、pj scope は他セッションの state へフォールバックせず**スキップ**する（fail-closed、2026-08-19）。`session_id` が一切無い場合（legacy 呼び出し）に限り、pj scope は最新の `_projects/_state/*.json`（mtime）へフォールバックし、state file が一切無ければ pj scope は綺麗にスキップする。解決が CWD だけに依存しなくなったため、`cd` の無い **VSCode 拡張でも動作する**。marker hook は毎ターン `active wiki: <root> (scope: pj|workspace|cwd|child)` を表示し、解決された wiki が常に可視になる。

## 使い方

典型的なセッション：

1. **wiki に入る。** 解決は自動（上記「active な wiki の解決」参照）— wiki root へ `cd` するか、pj/workspace scope に任せるか、`--root <path>` を渡す。scope hook はそのターンに `wiki-active`、`active wiki:` 行、そして `[wiki:on]` の leading-line 指示（taskflow の `[pj:…]` と同様。`[wiki:on]` はこのセッションで wiki が on であること — `[wiki:off]` と対になるトグルの状態 — を示し、ページを読んだことは示さない。読んだことは `/wiki-reads` が示す。「セッションが何を読んだかを確かめる」参照）を注入する。どの scope でも、filing は利用者が選ぶことだという文も加わる（`/wiki-file` は利用者だけが実行できるので、残す価値のあることが決まったターンは、その 1 行の言及で終えられる）。**pj** scope で解決した場合は `[wiki<->taskflow]` の棲み分けガイドも加わる（wiki の記事は作業を追っていない人のために書く／作業が進むと正しくなくなること — 次の作業、未完了、今の失敗 — はプロジェクトのタスクに置く／記事を filing するのは利用者が選んだときだけ）。このガイドは project-notes の役割を定義しない。pj scope ではさらに、別の `PostToolUse` hook が、プロジェクトの `project-notes/specs/` か `project-notes/investigations/` へのノート保存の後に `/wiki-file` の 1 行の提案を促す（「project note を保存した後の提案」参照）。何も解決しなければ何も注入されない（下の「Read-path guard」は解決に依存しない）。

   **セッション単位でトグル — `wiki:on` / `wiki:off`。** wiki が解決されている限り既定は on。プロンプトの任意の位置に `wiki:off` を含めると、現在のセッションだけ静かにできる：hook は `wiki-active` / filing の注入を抑止し、最小限の `[wiki:off]` 通知のみを注入する（Claude は返答の冒頭に `[wiki:off]` を出し、wiki に触れない）。`wiki:on` で戻す。状態は解決した wiki root 直下の per-session marker（`.llmwiki.toggle.d/<session_id>.off`、存在 = off）なので、**セッション内では sticky**、**新しいセッションは on** で始まる。プラグインに恒久的な off の設定は無い：`SCHEMA.md` の `activation_scope` キーは INERT で、hook を止めない。wiki が一切解決されない場合、`wiki:on|off` は無視される（何も注入しない — pj 未割当と同型）。

2. **何かを入れる。** コマンドは**対象**で命名されている — ドキュメントか、今している会話か、他セッションのログか：

   ```
   /wiki-ingest-docs ./docs/rfc-routing.md       # 3rd-party ドキュメント（FE-B → source tier）
   /wiki-ingest-docs ./docs/rfc.md external=https://example.com/rfc   # citation 用の permalink を付ける（source-ref 台帳に記録される）
   /wiki-file                                    # 今のこの会話の直近の往復（`--whole-session` で全体。FE-B' → derived tier、doc_type=transcript に pin）
   /wiki-ingest-sessions --workspace             # 他セッションのログを scope 指定で
   ```

   `/wiki-ingest-docs` の引数は**クォートした glob** や**ディレクトリ**も指定できる — driver が（シェルではなく）Python で展開し、**1 ファイル 1 トランザクション**で ingest する：

   ```
   /wiki-ingest-docs "./docs/**/*.md"            # クォートした glob：Python で展開、wiki 内部パスを除外、1 ファイル 1 トランザクション
   /wiki-ingest-docs ./docs/                     # ディレクトリ：./docs/**/* として展開し、テキスト系 allowlist に限定
   ```

   ディレクトリの場合はテキスト系 allowlist（`.md` / `.markdown` / `.txt` / `.text` / `.json` / `.jsonl`）のみ拾い、非テキスト（例：画像）はスキップする。バッチでは 1 ファイルの失敗は**そのファイルだけ**ロールバックして続行し、末尾に `N total / M succeeded / K failed / S dedup-skipped` のサマリを報告する（ページのプレビューであなたがファイルを飛ばした、または sweep を止めたときは、当てはまる項だけを並べた 1 行 `skipped by you: <n> / stopped at: <file> / not started: <u>` が続く。飛ばした・止めたファイルは failed に数えない）。0 件マッチはエラー。ロックが保持されている（`.llmwiki.lock already held`）、`stale-journal:` が報告された、後続の手順が `no .llmwiki.txn sidecar` / `REFUSED no-journal` / `lock ownership mismatch` を報告した、という場合はファイル単位の失敗ではない：sweep はそこで action `stopped` を返して止まり、スキルがそれを報告する（下の「回復（recovery）」参照）。

   相対の glob / ディレクトリは現在の作業ディレクトリ（単一ファイルの引数と同じ基準）を基準に展開し、絶対パスも指定できる。除外するのは wiki 内部のパスと `.git/` だけ：llm-wiki の状態ファイル・フォルダ（`.qmd/` を含む）と `.git/` は任意の深さで、`raw/`・`wiki/`・`SCHEMA.md`・`log.md`・`index.md` は wiki root の直下だけを除外する。それ以外の場所にある同名のフォルダやファイルは列挙される。リポジトリの root から `**` を使うと `.venv/` や `node_modules/` のような vendored ツリーも列挙される。既定の `write_mode=explicit` では、ロックも書き込みも行われる前に、バッチ先頭の問いで基準ディレクトリとファイルの一覧が示される。

   何かが書き込まれる前に、解決値の一行宣言（`[wiki] write_mode = explicit (default)` …）が出る。既定の `write_mode=explicit` では、提案されたページを書く前に見られる：Stage 1 の後・Stage 2 の前に、提案された各ページ（パス、新規か既存ページの上書きか、題、要旨）が一覧され、`Yes, write these pages` と承認するまで何も書かれない。1 ファイルの実行が訊くのはこの 1 回だけ。glob / ディレクトリの実行は、まず入力集合について 1 回訊く（`Yes, show each file's pages before writing` / `Yes, write without showing pages` / `No, cancel`）。1 つ目を選ぶと、ファイルごとに `Yes, write these pages` / `Skip this file` / `Stop the sweep` を訊き、それ以外の答えは sweep を止める。このファイルごとの問いは、そのファイルのトランザクションが開いている間に出るので、答えるまでロックは保持され、答えないまま放置すると、sweep を続けるか取り消すまでロックが保持される（下の「回復（recovery）」の「終わっていない sweep」参照）。`write_mode=implicit` は何も訊かず、報告に書き込んだページの一覧が付く。訊く手段のない実行（`claude -p`）は、`write_mode=implicit` を指定しない限りロックの前に止まり、訊く手段があって答えが返らない実行は巻き戻される。`claude -p` では、Stage の subagent が sweep の temp ファイルを `Read` できるよう許可も要る（例：`--allowedTools Read`）。Claude Code 2.1.326 では、これが無いとプロジェクト dir の外の `Read` が拒否されて項目が失敗した（観測。`docs/test-constraints.md` 参照）。ingest 全体は（ファイル単位の）単一のファイルジャーナル・トランザクションなので、失敗や、ページのプレビューでの却下・スキップ・停止の際は、そのファイルが ingest 前の状態にロールバックする（入力集合の問いでの却下はロックの前なので、巻き戻すものがない）。

3. **質問する。** 自然言語で尋ねるだけ — 例：*「retry backoff について何を決めたっけ？」*。Claude は hook が注入する `search` コマンドで wiki を引き（ページ本文を検索し、一致した行を返す）、返ったページを `wiki/` と `wiki/derived/` の両方から読み、各 claim をページパスで citation する（パスが source / derived tier を示す）。wiki への Grep は拒否される（「Read-path guard」参照）。これは read-only。

4. **会話を filing（任意・明示）。** query 自体は書き込まない。会話が生んだものを残す手段は 2 つある：

   ```
   /wiki-file                                       # この会話の直近の 1 往復
   /wiki-file --last=3                              # 直近の 3 往復
   /wiki-file --whole-session                       # セッション全体。提案されたページを承認してから書く
   /wiki-file --whole-session retry-policy の議論だけ  # セッション全体のうち、あるトピックだけ
   /wiki-file --last=3 --refile                     # 直近の 3 往復を、以前の実行が filing 済みとして記録していても Stage 1 に見せ直す
   ```

   `/wiki-file` はセッション ID もパスも要らない：source を実行中セッションに固定し、FE-B' パイプラインを pin し、自分の起動ターンの手前で投影を打ち切る（コマンドは指示であって会話内容ではない）。範囲を決めるのは自由文ではなくフラグ：既定は直近の 1 往復、`--last=<N>` で直近 N 往復、`--whole-session` でまだ filing していない全ターン、`--refile` で以前の実行が filing 済みとして記録したターンを Stage 1 に見せ直す。往復は、この会話であなた自身が発言したところから始まり、サブエージェントの結果通知や中断マーカーでは始まらない。コマンド後の自由文は *何を記録するか* を絞り、`--whole-session` のときに限って *どのターンを* filing するかも絞る。パイプラインは切り替えない。書かれるのは、会話が扱った主題についての記事であって会話そのものではない：承認された決定、確かめた知見、対象領域の日付つきの出来事は残り、残りの作業や未解決の事項は残らず、会話の進み方は `raw/` とセッションログに残る（「記事、日付つきの行、更新」参照）。wiki にその主題の記事が既にあれば、2 つ目のページは作らず更新する。決定が残るのは、承認と承認された中身の両方が範囲の中にあるときだけ：承認が中身より後の往復にあるなら、`--last=<N>` でそこまで遡る。`--whole-session` は、`write_mode` によらず、何かを書く前に提案されたページ（パス、新規か上書きか、題、要旨）を見せる。範囲内に残すものが無ければ、filing は 0 ページで commit し、そのターンを filing 済みとして記録する。再実行は差分のみ：turn ledger が前回 filing 済みのターンを落とす。ledger が記録するのはターンを Stage 1 に一度見せたことであって、そこからページができたことではない。このセッション自身のターンを見せ直すのが `--refile`（下の「Refile」参照）。

   読んだ回答をそのまま残すには 2 段の手順を使う：まとめを頼む — 例：*「この調査を、決定と確かめた知見に分け、それぞれ確かめた日付と対象を付けてまとめて」* — 、返った回答を読んでから、*「それをページとして保存して」* と頼む。読んだ回答がそのまま `wiki/derived/` 配下に着地し、3 キーの header（`provenance: derived`、`derived_origin: conversation`、`doc_type: default`）が付く。その名前のページが既にあれば何も書かれず、Claude があなたに尋ねる：別のページ名で保存する（文面は読んだとおりのまま）か、`/wiki-file --last=<N>` を使う（会話の往復を書き直し、既存の記事を更新することもある。`write_mode=explicit` なら、書く前に新規か既存ページの上書きかを添えてページを見せる）。1 回の依頼で両方頼む（*「まとめて保存して」*）と、先に中身を見せ、あなたが承認してからだけ書く。

   （セッションが `wiki:off` の間は filing も抑止される。先に `wiki:on` で再有効化すること。`wiki:on|off` は文字列先頭または空白の直後でのみ発火し、case-insensitive なので token の途中にはマッチしない。）

5. **Lint。** `/wiki-lint` がグラフ / index 検査と transcript の decision floor を実行し、優先順位付きの「next questions」リストを返す。read-only。

6. **wiki を閲覧する。** `/wiki-view` がローカル HTML ビューア（`http://127.0.0.1:17330/`）を起動し、wiki の `wiki/` + `wiki/derived/` ページをレンダリング（サニタイズ済・CSP 付与・loopback Host のみ）して `[[wikilinks]]` をクリックで辿れるようにする。read-only。別 viewer がポートを保持中は起動を拒否する。停止は専用の **`/wiki-view-stop`** — ポート 17330 をクロスプラットフォームに解放する停止スキル（`/wiki-view` 節参照）。

7. **Promote。** `wiki/derived/` のページが source tier に値する時：`/wiki-promote wiki/derived/retry-policy.md`。明示的な承認と contamination チェックの後、`wiki/retry-policy.md` へ move し inbound link を rewrite する。derived→source の唯一の経路。

**回復（recovery）。** ingest が中断（プロセスが途中で kill）されると `.llmwiki.lock` と `.llmwiki.txn.d/` のジャーナルディレクトリが残ることがある。扱いは 3 通りに分かれる：

- **自動回収（生存確認あり）。** **単独の** stale lock — 死んだプロセスが残し、進行中トランザクションが無い（ジャーナルも sidecar も無い）もの — は次の ingest で自動回収される。記録された所有 pid の生存を確認し、疑わしきは held 扱いの fail-closed なので、稼働中の ingest は決して奪わない。
- **自動では回収されないもの。** ジャーナルや sidecar を伴う lock（中断されたトランザクション）や、`begin` が報告する `stale-journal:` は、ingest スキルも消さない。止まって報告する。
- **手動の `abort`（2 段の手順）。** operator が `abort` verb を実行すると、ingest 前の状態へロールバックし（ジャーナルを再生して orphan な `raw/` 生成物を除去し）lock を解放する。トランザクションの sidecar が書かれる前にクラッシュした場合でも回復する（sidecar だけでなくジャーナル / lock を手掛かりにする）。この場合は、そのプロセスが終わっていれば token は要らない。トランザクションに sidecar があるとき、token なしの `abort` は何も変えない：exit 2 で終わり、そのトランザクションの token・origin・source・開始時刻・最後に記録された段の時刻を出す。ロールバックするには、`--txn=<token>` を付けて `abort` をもう一度実行する。処理の印を残す verb（`plan-fanout`、`finish`、`apply-finish`、`ingest-apply`）がそのトランザクションを処理している間も、`abort` は exit 2 で拒否する（sidecar が無いときは lock の持ち主のプロセスが動いている間も）。`sweep-start` と `sweep-next` はそのような印を残さない。名指しされた pid が動いていない場合（pid の再利用など）は `--not-running=<pid>` を渡す。verb と verb の間にいる、あるいは答えを待っているセッションが戻ってくるかどうかは `abort` には分からない：`--txn` を渡すのは、戻ってこないというあなたの宣言であり、そのセッションに対して実行するとその ingest の変更が消え、その ingest の次の手順は `no .llmwiki.txn sidecar` で失敗する。名指しする前に、この wiki root に取り込み中の別のセッションが無いこと、そのトランザクションを開いたセッションが verb の間や答えの待ち状態にないことを確かめること。

実行のしかた（1 回目で token が出る。2 回目でそれを指定する）：

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest abort <wiki-root>
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest abort <wiki-root> --txn=<token>
```

**終わっていない sweep。** sweep（`/wiki-ingest-docs`、`/wiki-ingest-sessions`）が終わらずに止まる（セッションが終わった、質問に答えないままだった、文脈が圧縮された）と、`llmwiki-sweep-*` ディレクトリが残り、項目が開いていればその項目の lock とジャーナルも残る。これは上の stale lock の場合とは別のものである。`sweep-next --sid=<セッション ID> --pending` は待っている action を示すので、セッションは続けられる。`sweep-next --sid=<セッション ID> --cancel` は sweep を終え、この sweep 自身が開いた取引（開いたときに記録した lock の token で見分ける）だけを巻き戻す。自分のものと示せない取引には触れず、残骸として報告し、その回復は上の `abort` が operator の手段のまま。同じ wiki root とセッション ID への新しい `sweep-start` は、古い sweep が終わっていない間は拒否される（exit 2）。

## 操作

操作は active wiki を multi-scope（prompt>pj>workspace>cwd>child）で解決するため、wiki へ `cd` せずに動作する。特定の wiki を明示指定するには `--root <path>` を渡す。

全 CLI entrypoint は起動時に stdio を UTF-8 に固定する（stdin は strict — 破損入力は fail-fast、stdout/stderr は `errors="replace"` — 報告は決して crash しない）。ホスト locale や `PYTHONIOENCODING` より優先される。これは Windows で重要で、pipe 接続された Python の stdio は既定で ANSI コードページ（日本語環境では cp932）となり、write verb（`file`・`ingest-apply` は STDIN からページ内容を読む）を流れる UTF-8 ページ内容を拒否・破損させていた。cp932 強制 subprocess での非BMP round-trip contract テストで固定済み。

### scope 検出

有効化は `UserPromptSubmit` hook（`hooks/wiki_marker_inject.py`）として実装され、この hook は `SCHEMA.md` の `activation_scope` / `read_grounding` キーを読まない（どちらも INERT）：毎ターン active wiki を multi-scope（prompt>pj>workspace>cwd>child、`wiki_root_resolver` 経由）で解決する。この時そのターンの `session_id` を渡すため、pj scope はこのセッション自身の state file**だけ**を読む — 他セッションの state への mtime-latest フォールバックは行わない（上記「active な wiki の解決」参照）。解決できれば `wiki-active` コンテキスト（解決した root と scope を含む。CWD が wiki root でなくても — 例えば VSCode 拡張 — wiki が可視になる）、`[wiki:on]` の leading-line 指示（トグルの状態：このセッションで wiki が on であること。ページを読んだことの記録ではない — 「セッションが何を読んだかを確かめる — `/wiki-reads`」参照）、filing は利用者が選ぶことだという文、そして pj scope 限定で wiki↔taskflow の棲み分けガイドを注入する。どの scope でも解決できなければ silent に exit し何も注入しない（wiki の外では、この hook はプロンプトに何も足さない）。注入されるコンテキストが、解決した wiki 用の正確な `search` コマンドを示し、query はそれで行われる。書込を伴う操作は明示的コマンドで、hook には依存しない。もう 1 つの hook、`PreToolUse` のガードが、wiki の中身への Grep と Bash / PowerShell の文字列検索を拒否する（「Read-path guard」参照）。ガードは wiki が解決することに依存しない。プラグインを有効にしたすべてのセッションで、Grep・Bash・PowerShell の呼び出しのたびに起動し、その呼び出しが `.llmwiki` マーカーのある wiki の中身を検索するのでない限り何も出さない。

hook は `wiki:on|off` トグルも扱う：プロンプト中の `wiki:on`/`wiki:off` マーカーが per-session フラグを設定する（解決した wiki root 直下に `.llmwiki.lock` / `.cc-turn-ledger.jsonl` と並べて `.llmwiki.toggle.d/<session_id>.off`、存在 = off として保持。`llmwiki/core/wiki_toggle.py` が管理し、best-effort で放置セッションを mtime prune する）。off の間は `wiki-active` / filing ブロック全体を抑止し、最小限の `[wiki:off]` 通知のみ注入する。トグルは wiki が解決された時のみ効き（それ以外は何も注入しない）、セッション sticky で既定 on（新しいセッションは on で始まる）。トグルディレクトリは ingest から強制除外される（self-ingestion guard の `.llmwiki.toggle.d`）。`.llmwiki.txn.d` と同様で、提案の状態ディレクトリ `.llmwiki.offer.d`（下記）も同じく除外される。

**project note を保存した後の提案。** 3 つ目の hook、`PostToolUse`（`hooks/wiki_note_offer.py`、matcher `Write|Edit`、判定は `llmwiki/core/note_offer.py`）は、Write / Edit のたびに起動し、次がすべて成り立つときだけ何かを出す：呼び出しが主スレッドのもの（サブエージェントの payload には `agent_id` があり、スキップする）／payload に `session_id` がある／ファイルが `project-notes/specs/<name>.md` か `project-notes/investigations/<name>.md`（`index.md` を除く。`\` と `/` は同じに扱う）／このセッションで wiki が **pj** scope で解決し、on である（`wiki:off` で止まる）／ノートがその wiki の隣の `project-notes/` の中にある／このセッションでそのノートをまだ促していない。成り立てば、`[wiki-offer]` の cue を加え、Claude に返答の最後で `/wiki-file` を 1 行で提案させる（ノートが記録する作業が直近の 1 往復より長いときは `--last=<N>` を添える）。何も書かない。`/wiki-file` を実行できるのは利用者だけ。促したノートは per-session で `<wiki root>/.llmwiki.offer.d/<session_id>` に記録される（1 行 1 ノート、`project-notes` からの相対パス、トグル状態と同じく 7 日で prune）。状態の扱いに失敗したら提案は出ず、ツール呼び出しにエラーは出ない。hook の登録は read guard と同じく `|| true` で終わる。

### ドキュメントの Ingest — `/wiki-ingest-docs <path-or-glob> [doc_type=...] [external=...]`

書込を伴う 3 コマンドは、パイプラインの重さではなく**対象**で命名されている：`/wiki-ingest-docs` はドキュメント、`/wiki-file` は今している会話、`/wiki-ingest-sessions` は他セッションのログを取る。3 つとも同じ 2 段 `extract → apply` core を単一のファイルジャーナル・トランザクション内で回す。

`/wiki-ingest-docs` は 3rd-party ソース（FE-B）を ingest する。引数は単一ファイルのほか、**クォートした glob**（`"./docs/**/*.md"`）や**ディレクトリ**（`./docs/`）も指定できる：driver が（シェルではなく）Python で、現在の作業ディレクトリを基準に展開し（絶対パスも指定できる）、wiki 内部パス（llm-wiki の状態名と `.git/` は任意の深さで、`raw/`・`wiki/`・`SCHEMA.md`・`log.md`・`index.md` は wiki root の直下だけ。それ以外の場所にある同名のフォルダやファイルは列挙される）を強制除外し、ディレクトリの場合はテキスト系 allowlist（`.md` / `.markdown` / `.txt` / `.text` / `.json` / `.jsonl`）に限定する。Windows の Git Bash では、絶対パスの glob はドライブ形式（`"C:/docs/**/*.md"`）で書く。MSYS 形式の glob（`"/c/docs/**/*.md"` など）は変換されないまま driver に届き、何にも一致しない。glob/ディレクトリは**1 ファイル 1 トランザクション**で ingest し、1 ファイルの失敗はそのファイルだけロールバックして続行、末尾に `N total / M succeeded / K failed / S dedup-skipped` のサマリを報告する（0 件マッチはエラー）。ロック保持やその他のトランザクション残骸はファイル単位の失敗ではなく、実行全体を止める（上記「回復（recovery）」参照）。

`external=<url>` は ingest 対象ドキュメントに citation 用の permalink を付ける。これはページ frontmatter には書かれない：driver が wiki root の **source-ref 台帳** `.llmwiki.source-ref.jsonl` に追記する — append-only な JSON Lines で、1 レコード = 1 raw 生成イベント。raw の wiki 相対パス、content hash、`provenance`、`derived_origin`（あれば）、`doc_type`（あれば）、`external_locator`（指定された場合のみ）、記録日を保持する。**絶対パスは決して記録しない。** この台帳は `.cc-turn-ledger.jsonl` と同じ driver-written state file クラス：エンジンが書き、ingest トランザクションの journal に載り（rollback でレコードごと戻る）、Stage 2 の allowlist write ツールは構造的に触れない。

`external=` は **FE-B 専用** — permalink は 3rd-party ドキュメント固有の属性である。projection origin には外部の原典が存在しないため、`--kind=fe_b_prime`（cc-log）や `--kind=fe_pi_log`（pi-log）と併せて `--external` を渡すのは、無音で捨てるのではなく **usage error**（`EX_USAGE=64`、fail-closed）とする — `--cutoff` を `--kind=fe_b` に渡した場合と同型の扱い。よって `/wiki-file` と `/wiki-ingest-sessions` は `external=` 軸を一切受け付けない。

現時点では 2 つの制限がある。**dedup no-op**（wiki が既に保持する内容の再 ingest）では台帳に追記しない。そして**既存 wiki の migration は不要**：raw 本文・content-hash 規則・raw のファイル名規則はいずれも変更していないため、台帳にレコードの無い raw は単に locator 未記録であり、台帳が存在しなかった時点と等価である。この状態を後から **backfill することはできない** — `raw/` の redaction 済みコピーから元 URL は復元できないため。

3 つとも多段 orchestration（`begin` → Stage 1 subagent → Stage 2 subagent → `apply-finish`）なので、**能力の高いモデル**で実行すること：軽量/最小モデルは Stage 2 apply dispatch を取りこぼしたり 最後の `apply-finish` を省いたりしがちで、トランザクションが **open** のまま残る。`/wiki-ingest-sessions` と `/wiki-ingest-docs` では、sweep のコード（「sweep の動き方」参照）が `begin`・`plan-fanout`・`apply-finish`・`finish` を自分で実行するので、モデルがこれらの手順を選んだり省いたりすることはもうない。ただし各 subagent をプロンプトを変えずに起動し、`sweep-next` を呼び直す必要は残り、軽いモデルでの挙動は測っていない。`/wiki-file` は従来どおりモデルが手順を回す。open のまま残ったトランザクションは（`.llmwiki.lock` / `.llmwiki.txn` が残存しページ未生成 — スキルは止まって報告し、他の ingest が動いていないこと、そのトランザクションを開いたセッションが verb の間や答えの待ち状態にないことを確かめたうえで operator が `abort` verb で解消する。上記「回復（recovery）」節参照）。

- **Stage 1（extract）** — `wiki-ingest-extract` subagent が redaction 済み・untrusted の raw ソースを**構造的に書込ツールなし**で読み、提案編集のみを出力する。`begin` が書いた既存ページの一覧（`catalog_path`）も読み、ソースが記事のある主題に何かを足すときは、新しいページではなくそのページの更新を提案する（「記事、日付つきの行、更新」参照）。
- **Stage 2（apply）** — `wiki-ingest-apply` subagent が**構造的に書込ツールなし**でページ更新を執筆し（自分の cluster の各ページについて、まず wiki root の下のそのパスに既にあるページを Read し — wiki root は orchestrator が渡す —、既存のページは Stage 1 の `op` が何であれ、その更新として書く）、page manifest として返す。orchestrator（2 つの sweep スキルでは `sweep-next` のコード）がそれらの manifest を allowlist write ツール（`llmwiki/write/write_tool.py`）に複合 `apply-finish` verb 経由で通す。同ツールは書込先を `wiki/`・`wiki/derived/` に限定し、`SCHEMA.md` / `.llmwiki` / `raw/` / 絶対パス / traversal を拒否し、置き換えるページの日付で始まる行を更新が落としていれば、その行をページの末尾に足し戻し（「記事、日付つきの行、更新」を参照）、budget でゲートする。touch ページが `apply_fanout_k` を超えると Stage 2 は per-cluster の apply worker に fan-out する。その後 `apply-finish` が各 cluster の manifest を適用し、index / log / commit を join 後に中央集約する。提案された touch ページ集合の総数はまず `max_count` でゲートされる：これを超える ingest は fan-out せず human gate へエスカレートするため、per-worker の書込 budget が cluster 数だけ暗黙に乗算されることはない。fan-out 時、各 cluster の worker はコード算出の絶対 manifest パス（`plan-fanout` が返す `manifest_paths`）も受け取るため、temp ファイルパスを自分で再構成する必要がない。

**sweep の動き方（`/wiki-ingest-docs`（単一ファイルも glob も）と `/wiki-ingest-sessions`）。** ループはコードが持つ：`sweep-start` が項目の集合（ファイル、または順序づけたセッション）と `write_mode` と最初の action を決め、`sweep-next` が項目ごとに既存の verb（`begin`・`plan-fanout`・`apply-finish`・`finish`）を同じ process の中で合成して、項目 1 つ＝取引 1 つ、一度に 1 項目で進め、位置・カウンタ・要約を system temp 直下の 1 つの `llmwiki-sweep-*` ディレクトリの中の状態ファイルに持つ（sweep の temp ファイルはすべてその中にあり、sweep が終わると消える。放置された dir は 24 時間の prune の対象）。どちらの verb も 1 つの JSON を出し、`action` は `dispatch`（示された subagent を、与えられた `subagent_type` と `prompt` のとおり、フォアグラウンドで起動する）、`ask`（示された質問をする。答えは選んだ選択肢の記号を `--answer=<記号>` で返す）、`done` または `stopped`（要約を含む `report` を表示する）のどれか。モデルは subagent を起動し、質問をし、`report` の行を表示して、`sweep-next` を呼び直す。何も数えず、失敗時の経路も選ばない。終了コードは既存の対応のまま：0 = action を返した、2 = 状態の通知（残骸や wiki root でないことによる `stopped`、終わっていない sweep がある、進行中の sweep が無い）、3 = 運用上の失敗、64 = 使い方の誤り。`sweep-next --pending` は待っている action を出し直し、状態は変えない（文脈の圧縮の後に使う）。`sweep-next --cancel` は sweep を終え、この sweep 自身が開いた取引がまだ開いていれば巻き戻し、ディレクトリを消す。終わっていない sweep がある wiki root とセッションに `sweep-start` をすると exit 2 になり、この 2 つを案内する。個別の verb と `/wiki-file` は sweep のコードを通らない。個別の verb は、後述のとおり `--txn` を取る。

**sweep での Stage の返答。** plugin の `PostToolUse` hook `hooks/wiki_sweep_capture.py`（matcher `Agent|Task`、`|| true` で登録、標準ライブラリのみ）が、Stage の subagent の返答を、`sweep-next` がその起動のために登録したパスへ保存するので、親のモデルが返答や manifest を手で写すことはない。`sweep-next` は Stage のプロンプトの最後に `llmwiki-capture: <登録ファイルのパス>` の行を置く。hook はその行が無い呼び出しを無視し、登録が system temp 直下の `llmwiki-sweep-*` ディレクトリの直下にある `reg-<n>.json` で、呼び出しが主スレッドのもの（`agent_id` が無い）で、セッション ID・`subagent_type`・プロンプトの SHA-256 が登録と一致し、subagent がフォアグラウンドで動き（`status` が `completed`）、出力がまだ無いときだけ、一度だけ排他的に書く。満たさないときは登録の隣に理由のファイルを書くだけで、項目はその理由つきで失敗として報告されロールバックされる（hook を無効にしていると理由は `the capture hook did not save a reply` になる）。hook が書くのは登録された出力と理由のファイルのパスだけで、wiki root の下には決して書かず、plugin を有効にしたセッションの `Agent`/`Task` 呼び出しごとに動くが、`llmwiki-capture:` の行が無い呼び出しにはすぐ戻る。

**projection ページの metadata。** cc-log / pi-log の取引では、`apply-finish` と granular な `ingest-apply` の両方が、manifest に含まれる新規・更新ページすべての root に `provenance: derived`、`derived_origin: cc-log` / `pi-log`、`doc_type: transcript` を設定する。値の正は worker ではなく transaction sidecar。同じページを異なる origin が更新したときは最後の projection 取引の値になる。manifest ファイルは不変で、保存ページとの差はこの root の 3 行だけ。他の header 行と本文全量は Windows の改行も含め UTF-8 bytes をそのまま保持し、3 行を含む最終 candidate について、足りない日付行を足し戻してから byte budget を検査する。raw・台帳・未更新ページ・FE-B のページは正規化も backfill もしない。`file` verb（2 段の回答保存）は、自分の root の 3 行 — `provenance: derived`、`derived_origin: conversation`、`doc_type: default` — を付けてページを書く。本文が既に header で始まるときは、この 3 キーを置き換え、他の行は残す。

ページの検査は header 境界と root の軸を対象とし、他キーの YAML 値は解析しない。他キーの flow・quote・anchor・入れ子・複数行の値は不透明なまま保持する。非対応の header 構造や scalar でない root の軸は `page_frontmatter`、sidecar origin の欠落・不正、CLI origin との不一致、projection doc_type が transcript 以外なら `transaction_metadata`（FE-B と空 manifest でも origin を照合）となる。受理する形は `templates/wiki/README.md` を参照。compound は全 candidate を最初のページ書込前に準備し、REJECT 時は取引全体を rollback してから exit 1 / `rolled_back: true` を返す。granular は exit 1、その呼出の書込・receipt はなく、rollback 済みとは報告しない。先行する書込を戻すには orchestrator が `finish fail --txn=<token>` で閉じる必要がある。成功 JSON は不変。

`begin` は `.jsonl` ソースに対し fail-closed：`--kind` が省略または `auto` で、ソースパスが `.jsonl` で終わる場合、`begin` はそれを（lock も書込も一切行わず）ingest 拒否する — session log を暗黙に plain text 扱いしない。このゲートは docs 掃引自身を守る：テキスト系 allowlist は `.jsonl` を含んだままなので `/wiki-ingest-docs ./docs/` はツリー内のセッションログを列挙しうる。拒否されたファイルはサマリで `failed` と数えられ実行は続行する。よって `/wiki-ingest-docs` は `--kind` を一切渡さない（明示 `--kind=fe_b` は `auto` と同じ origin に解決されるため、機能上の利得はゼロでゲート無効化の効果しかない）。`/wiki-file` と `/wiki-ingest-sessions` は固定の `--kind=fe_b_prime` を渡す。本物の `.jsonl` DATA ファイルを ingest したい operator は、直接 CLI 呼び出しで `--kind=fe_b` を手で渡す。

`begin` は取引の token を `txn` として出力する（dedup no-op では `null`。取引は開かない）。スキルを介さず verb を直接呼ぶときは、以後の `plan-fanout`・`apply-finish`・`ingest-apply`・`finish` の呼び出しすべてに `--txn=<token>` として渡す。付けないと verb は `EX_USAGE=64` で終わり、別の取引の token を付けると exit 2 の `lock ownership mismatch` で終わる。どちらも何も変わらない。自分の `begin` が `.llmwiki.lock already held` で失敗した呼び出し側は自分の token を持たないので、これらの verb に拒否され、他のセッションの ingest を取り違えて進めたり閉じたりすることはない。これは取り違えを防ぐ仕組みであって、token を自分で取りに行く呼び出し側を防ぐものではない：lock ファイルにも token があり、token なしの `abort` はそれを出力する（上記「回復（recovery）」参照）。

### この会話を filing — `/wiki-file [--last=<N> | --whole-session] [--refile] [--root <path>] [絞り込みの自由文]`

**実行中セッション**を derived synthesis として filing する。パスもセッション ID も不要：source は現 sid に固定、パイプラインは FE-B' に固定、投影は自分の起動ターンの手前で打ち切られる — コマンドは wiki への指示であって会話内容ではないため、それ以降の narration ごと除外される（直前ターンの回答は filing される。捕捉されないのはこの実行自身の報告だけで、cutoff 以降の残すべき内容は次回の実行が拾う）。

**範囲。** 既定は直近の 1 往復；`--last=<N>` で直近 N 往復；`--whole-session` でまだ filing していない全ターン（2 つのフラグは排他。`--refile` と組み合わせると、セッションの全ターン）。往復は、この会話であなた自身が発言したところから、次の発言の直前まで。始まりはコードが見つける（`begin --exchanges=<N>`。cutoff の後、ledger 差分の前に適用）：サブエージェントへの指示、その結果通知、中断マーカーは往復の始まりに数えない。委譲を使った会話でもあなたの質問が窓から落ちない。既定の窓では、決定が記録されるのは承認と承認された中身の両方が窓の中にあるときだけ。広げるべきときは下の 0 ページの項が `--last=<N>` を示す。

**絞り込みの自由文。** フラグの後の自由文は何が大事かを Stage 1 に伝える。パイプラインは切り替えず、プラグインの transcript 規則を覆さない。`--whole-session` のときだけ、削除専用のターン絞り込みも駆動する（`/wiki-file --whole-session retry-policy の議論だけ`）：driver が渡された各ターンの content hash を再計算し、削除ではなく編集された entry があれば ingest を拒否するため、モデルはこの経路でターンを書き換え・要約・捏造できない。絞り落としたターンは filing されないので ledger にも入らず、後日の `/wiki-file --whole-session`、またはそこまで届く `--last=<N>` で改めて filing できる。

**全体モードのプレビュー。** `--whole-session` では、Stage 1 の後・Stage 2 の前に、提案されたページ（パス、新規か既存ページの上書きか、題、要旨）を見せ、`Yes, write these pages` とあなたが承認したときだけ書く。それ以外の答え — `No, cancel`、修正、条件 — はすべてキャンセルで、何も書かれず、ターンも記録されない。filing する内容を変えたいときは、絞り込みの自由文を付けてコマンドを実行し直す。`write_mode=implicit` でもこのプレビューは飛ばせず、答えられない実行（`claude -p`）はここで止まる。無人の ingest には `/wiki-ingest-sessions` を使う。代わりに、通常の適用前の確認は 2 回目を問わない。

**0 ページ。** Stage 1 が何も提案しないとき、filing は 0 ページで commit し、範囲のターンを filing 済みとして記録し、通常の実行は以後提示しない（`--refile` は提示する）（`write_mode=explicit` では先に問う。問いは、filing したかったものがより前の往復で承認されたか説明されていたなら `--last=<N>` を示す）。`write_mode=implicit` では事後の報告でそう伝え、ここで承認された決定の中身がより前の往復にあると、次回そのターンと一緒に filing できるのは、両方を含む `--refile --last=<N>` を渡したときだけ。

再実行は incremental：turn ledger が前回所有済みのターンを落とし、ledger-skipped 数が報告されるため、incremental な再実行が無音の no-op になることはない。

**Refile。** ledger が記録するのはターンを Stage 1 に一度見せたことで、そのターンからページが書かれたことではない。そのため、0 ページだった、または望んだより少ないページしか書かれなかった実行のターンに、通常の再実行は戻らない。`--refile`（値を取らない素のフラグ。`begin` にそのまま渡される）は、同じ範囲（`--last=<N>`、`--whole-session`、絞り込みの自由文）の中で、ledger が既に持っている**このセッション**のターンを Stage 1 に見せ直す。無視されるのは、このセッションが持つ ledger の行だけ：他のセッションが持つターンは今までどおり落とされ `ledger_skipped` に数えられるので、子のセッションだけを refile しても親が持つ prefix は見せ直されない — 含めたいなら親も refile する。それ以外は変わらない：プレビューや確認、ページの gate は同じで、ledger に既にある hash の行が 2 つ目として増えることはない。投影した raw が既に存在するとき（セッションが変わっていなければ通常そうなる）、`begin` は dedup no-op で終わらず、既存の raw の上で取引を開いたままにする（`reused_raw: true`。rollback しても raw は残る）。`refiled` は見せ直したターンの数。見せ直すターンが 1 つも無い refile(`refiled` が 0、持っていたターンがすべて他のセッションのもの)だけは、今までどおり dedup no-op で終わる。`log.md` の行の題は `ingest <hash>` ではなく `refile <hash>` になる。費用は、見せ直すターンすべてに対する Stage 1 と Stage 2 の実行。Stage 1 は catalog を読み、wiki に既にある記事には更新を提案するが、refile で別の名前の 2 つ目のページができることは防げない。`--refile` は投影の source が要るので、`/wiki-file` と `/wiki-ingest-sessions` にだけ効き、`/wiki-ingest-docs` には効かない。

cc-log（FE-B'）入力は `doc_type=transcript` に pin され、プラグインが持つ規則（`agents/wiki-ingest-extract.md` の節 *Transcript: write the wiki's articles*）で wiki の記事として書かれる。この規則は wiki 自身の `transcript` 項目の内容にかかわらず効く（「記事、日付つきの行、更新」参照）。decision には決める側の話者の明示的な affirmative token が要る（`llmwiki/ingest/transcript_floor.py`、`llmwiki floor-check` として起動。沈黙は非承認）。token の無い claim は decision として書かれず、検討して採用しなかった案は、決定のそばに、採らなかったことと理由を書く。今の状態の記述は、根拠の日付と、何を確かめたか（会話が版かコミットを示していればそれも）を付けて書く。残りの作業や未解決の事項は書かず、会話そのもののページも作らない。

FE-B' の抽出は **fork 対応**：単一ファイル読み取りではなく、セッション（`session_id`）を — その agent/fork 子（親の `session_id` を持つ）を含めて — vendored DuckDB views（`llmwiki/ingest/cc_views.sql`。`inspect-cc-log` skill の `views.sql` を byte 単位で vendor したコピーで、sync され contract test で drift ガードされる）から projector `llmwiki/ingest/cc_log_project.py` で投影する。注入された boilerplate を除去し、圧縮要約 record（harness が作る過去ターンの要約。`isCompactSummary` が付く）を落とし、turn は content hash `md5(nfc_normalize(role) ‖ 0x1F ‖ nfc_normalize(text))` で **exact かつ長さ非依存**に dedup する（thinking ブロックは SQL レベルで除外）。wiki-local な **turn ledger**（`.cc-turn-ledger.jsonl`、`llmwiki/ingest/ledger.py` が書く）が各 owned turn の hash を初回 ingest で記録するため、同じセッションの再取り込み — またはセッション間で共有される prefix — でも各 turn は **1 回だけ** file される（first-ingested-owns、path 跨ぎ・再実行跨ぎで冪等）。ledger 差分はトランザクション内で journal され、さらに diff 自体が**トランザクションロック内**で走る：`begin` は turn 抽出をロック前（read-only）に行うが、seen-set の読み取りと owned turn の drop は `.llmwiki.lock` 保持後にのみ行うため、並行 ingest の `finish` が diff とロックの間に append で割り込めない（重複 file・first-owner 競合なし）。失敗したセッションは何も所有せず、次のセッションが共有 prefix を file し直す（欠落なし）。dedup/ledger の単位は **CC record**（`record_uuid`）であって会話 turn ではない：合成された replay record（1 record に複数の `USER:`/`ASSISTANT:` ブロックを埋め込んだもの）は 1 単位として扱い、会話粒度への分解は non-goal。

### セッション集合を ingest — `/wiki-ingest-sessions [--workspace | --pj <name>] [--root <wiki>] [--focus "<subject or kind>" | --no-focus] [--refile]`

Path B は**解決されたセッション集合の全 cc-log セッション**を 1 コマンドで ingest する。セッション集合は次の優先順で解決する — 明示 `--workspace`（workspace 全体の `_projects/_state/*.json` を project filter なしで union）；なければ明示 `--pj <name>`（`_projects/_state/*.json` を `project == <name>` で filter）；なければ no-args で解決済み wiki scope（`resolve-root` の `WIKI_SCOPE`）に追従する：scope `workspace` は同じ workspace 全体 union、scope `pj`/`prompt` はこのセッション自身の taskflow-applied project（`_projects/_state/<sid>.json`）を解決し、未解決なら `--pj <name>` を促して fail-closed、scope `cwd`（不変・legacy/standalone）— および CWD 近傍の wiki である scope `child` — は実行中セッションの CC プロジェクトディレクトリ（ground-truth：現在のセッションの `<sid>.jsonl` を含むディレクトリ）を解決する。その後 session id をセッション開始タイムスタンプの昇順に並べ、既存の per-transaction ingest サイクルを **1 セッション 1 トランザクション**でループする（failure-continue、glob ループと同じ `N total / M succeeded / K failed / S dedup-skipped` サマリ。ロック保持やその他のトランザクション残骸は 1 セッションの失敗ではなく、実行全体を止める — 「回復（recovery）」参照）。dedup は ledger 駆動なので、プロジェクトの成長に伴う再実行は **incremental**：既に所有された turn は skip され、サマリは解決したセッション数と **ledger-skipped turn 数**も報告するため、incremental な再実行が無音の no-op になることはない。0 件マッチ / セッション集合解決不能は明示的エラー（fail-closed）。

**書込確認。** read-only の `session-plan` JSON は、marker が指定する schema の `write_mode`（config が欠落・空なら既定 `explicit`）も、起動時の上書きを反映せず返す。skill は最初の `begin` より前に、明示 `write_mode=` の上書きがあればそれを、なければこの field を使う。batch 先頭の書込確認を省くのは `implicit` だけ（未知の非空値は `begin` と同じくそのまま返し、確認を省かない）。schema の I/O・UTF-8 エラーは `explicit` と推測せず、operational exit 3 で計画を止め、wiki には書き込まない。この field は読取時点の値であり予約ではない。転送するのは元の起動時の上書きだけで、`begin` は自身で設定を解決・宣言し直すため、間に変わった設定が反映されうる。これは確認材料の供給であり、コードによる承認強制でも docs-ingest の interface 拡張でもない。

**保存対象。** 記録されるのは、会話が主題について確定したことであって会話そのものではないので、何を残すかは利用者が選ぶ。`--focus "<subject or kind>"` は主題（`retry と backoff`）または種類（`決定と仕様だけ`）を名指しし、Stage 1 への文脈として届く。`--no-focus` は名指しせずに進めるという指示。どちらも無いと、lock する前に警告を示し、`write_mode` によらず 1 問（`Proceed without a target` / `Cancel`）を問う。答えられない非対話の実行は止まり、`--focus` か `--no-focus` を求める。focus が絞るのは Stage 1 が記録するものだけ：処理したセッションのターンはすべて focus にかかわらず filing 済みとして記録されるので、後で別の focus で取り込み直しても、`--refile` を付けなければそのセッションに新しいものは無い（残したターンだけを filing する `/wiki-file --whole-session` の絞り込みとは違う）。Stage 1 がページを 1 つも提案しないセッションは 0 ページで commit し、`succeeded` と数えられ、そのターンは filing 済みとして記録され、通常の実行は以後提示しない。サマリの最後に `focus: <text>` または `focus: none` が付く。

**Refile。** `--refile` は、集合の各セッションについて、そのセッションが ledger で既に持っているターンを Stage 1 に見せ直す（仕組みは `/wiki-file` の項のとおり：各 `begin` が無視するのは、最初の所有者がそのセッションである ledger の行だけで、先のセッションが持つ共有 prefix は今までどおり落とされ `ledger_skipped` に数えられる）。スコープ全体に Stage 1 と Stage 2 の費用がかかるので、lock する前に 1 回だけ確認する（`Yes, show them again` / `No, cancel`）。`write_mode`、`--focus`、`--no-focus` のどれにも依存せず、問いはセッションの数と、投影したターンの数（`project-batch` が `turns_total` で報告する。ledger 差分の前に数える）を示す。`write_mode=explicit` では、この問いが batch 先頭の確認も兼ねる。答えられない実行は何も書かずに止まる。サマリには `refiled turns: <n>` の行が加わり、raw が既に存在するセッションは、見せ直すターンがあれば dedup no-op とは報告されず、その raw の上で取引が全工程を回る。

`--pj <name>` スコープ（および no-args の `pj`/`prompt` 解決）は **taskflow が登録したセッションのみ**（`_projects/_state/*.json` の `project == <name>`）を対象にし、CC ディレクトリ全体ではない：`_state` ファイルの無いセッションは `--pj` 集合に入らない。`--workspace`（および workspace-scoped wiki での no-args）はこれを project 制限なしの全登録セッションに拡げる — あくまで taskflow が登録した範囲であり、CC ディレクトリ全体ではない。standalone/legacy リポジトリの全 CC セッションを対象にするには、cwd-scoped wiki で両フラグを省く（ドライバが CC ディレクトリを ground truth として解決する）。CC セッションログ corpus 全体（`~/.claude/projects`、および `$CLAUDE_CONFIG_DIR` 設定時はその `projects/` も）をセッションごとに再スキャンする（N セッション → N スキャン）のを避けるため、read-only の `project-batch` verb がループ前に全セッションの turn を **1 回**のスキャンで抽出する（per-session の turn ファイルを temp dir に書き、ループが cleanup する）。各 `begin` は `--turns` で抽出済み turn を受け取り、安価な per-session の dedup + ledger 差分のみを実行するので、ledger の read-after-write が逐次に保たれる。`sweep-start` はこれを自分の 1 回の呼び出しの中で行い、2 つのスキャン（session id の順序づけと projection）を、`~/.claude/projects` のすべてのログではなく、計画したセッションの最上位の `<sid>.jsonl` を持つ project ディレクトリだけに**絞る**：ある環境では corpus 全体のスキャン（13,521 ファイル、7.8 GB）が Bash 1 回の 600 秒の制限を超え、絞った呼び出しは 2 セッションで 2.3 秒、最大のディレクトリの 1 セッションで 6.3 秒だった（2026-12-04 計測）。絞り込みが読むのは計画したセッション自身のファイルがあるディレクトリだけなので、計画したセッションの記録が、計画したセッション自身のファイルを 1 つも持たないディレクトリにしか無い場合は読まれず、自身のファイルがもう無いセッションは turn が空になる。単独の `session-plan` と `project-batch` の verb は corpus 全体のスキャンのまま。

### Query — `search` verb と `wiki-query` skill

wiki が active で**かつ off にトグルされていない**時（`wiki:off` はそのセッションの注入を抑止する）、注入されるコンテキストが解決した wiki 用の正確なコマンド `llmwiki search <root> --q "<distinctive words>"` を Claude に渡す。`search` はページ本文の中身検索で、一致したページを関連度の高い順に返す（既定は上位 10 件、`--k N` で変更）。各ページに一致行とその節見出しが付く。Claude は関係しそうなページを `wiki/` と `wiki/derived/` の**両方**から読み、すべての claim をページパスで citation する。パスが trust tier を表す（`wiki/` = source、`wiki/derived/` = derived）。`wiki-query` skill はその結果の引き方・読み方を書いた文書で、description でも起動する。wiki への Grep は下の「Read-path guard」で拒否される。wiki を自分で grep したいときは、自分の端末で実行する。ページの行は日付で始まりうる（その日に対象領域で起きたこと）。記述は括弧つきの日付（決めた日か確かめた日）を持ちうる。query skill は、日付つきの記述に頼るときはその日付を示し、採用されなかった案と書かれた行を、採った決定として示さない（「記事、日付つきの行、更新」参照）。既定で read-only。明示的な自然言語の依頼（LLM 判断）がある時のみ回答を wiki へ filing する — 意図の判断を一切挟まず意図的に filing したい場合は `/wiki-file` を使う。読んだ回答をそのまま残す正式な使い方は 2 段の手順：まとめを頼んで読み、その後 *「それをページとして保存して」* と頼む。既に読んだ回答は問いなしで filing される。依頼 1 回で内容の作成も求める（*「まとめて保存して」*）と、ページの内容をそのまま見せ、`write_mode` によらず、あなたが承認してからだけ書く。どちらの経路でも redaction → write-tool ゲート → 単一トランザクションの包絡は同じ。`file` verb は上書きしない：既にあるページは、何も書く前に拒否される（`REJECTED exists`）。

### Read-path guard

`PreToolUse` hook（`hooks/wiki_read_guard.py`、matcher `Grep|Bash|PowerShell`）が、wiki の中身を search 経路に保つ。次を拒否し、拒否文は使うべき `search` コマンドをそのまま示す。

- 起点（`path`、無ければ作業ディレクトリ）か `glob`（`!` で始まる除外でなければ、その固定部分）が wiki の中身の領域にある Grep ツールの呼び出し。
- Bash か PowerShell のコマンドのうち、`grep`・`egrep`・`fgrep`・`rg`・`findstr`・`Select-String` / `sls`（と `git grep`）がそのようなパスを検索するもの — 被演算子として名指しする、同じパイプラインの上流のコマンドから渡される（`cat <page> | grep …`、`find <wiki> | xargs grep …`）、またはパスを指定しない再帰検索で作業ディレクトリが該当する場合。

wiki の中身の領域は、wiki root 自体（検索の起点として）、`wiki/`、`raw/`、`.qmd/`、`index.md`、`log.md`。`SCHEMA.md`、dotfile の台帳、その隣の wiki 以外のファイルは守らない。ガードは `.llmwiki` マーカーのあるすべての wiki に掛かる（active かどうかを問わない）。`wiki:off` でも効き、サブエージェントにも掛かる。セッションの状態は読まない。

止めないもの: Read と Glob ツール、wiki より上を起点にした検索（たとえばプロジェクトのルートでの `grep -r … .`）、その他のシェルの経路（`cat`、`awk`、スクリプト、実行時に組み立てるパス）。読取り経路を守るもので、安全境界ではない。失敗時は通す: hook がコマンドを解析できない、または失敗したときはツール呼び出しが進み、hook の登録（`|| true`）が起動器自身の失敗も通す。

wiki は専用のディレクトリに置く前提（「wiki の初期化」参照）。作業中のプロジェクトのルートが wiki root も兼ねている場合 — その注記が避けるよう勧めている配置 — は、そのルートからの再帰検索と `path` の無い Grep が wiki の検索として扱われて拒否される。拒否文は、探したいファイルのあるディレクトリ（たとえば `src/`）を起点にするよう Claude に伝える。wiki を専用のディレクトリに移せば避けられる。

Claude に grep で wiki を検索させる切り替えは無い。wiki を自分で grep したいときは、自分の端末で grep を実行する。

### セッションが何を読んだかを確かめる — `/wiki-reads`

`[wiki:on]` は、そのセッションで wiki が on であることを示すだけで、ページを読んだことは示さない。何を読んだかは、Claude Code が書くそのセッション自身のログにあり、読み取り専用の verb `llmwiki reads <root> --sid <session_id> [--last <N>]` がそれを一覧にする：利用者が始めた往復ごとに、wiki の `search` の呼び出しと wiki のページの Read を出す。**`/wiki-reads [--last=<N>] [--sid <id>] [--root <path>]`** は、実行中のセッションについてこれを回し（利用者だけが起動できる）、出力をそのまま写す：`--last=<N>` は最後の N 往復だけを出し、`--sid <id>` は別のセッションを読み、`--root <path>` は wiki を指す。報告はログからコードが作るもので、Claude 自身の申告ではない。

```
session <sid>  wiki <root>
exchange 1  2026-12-03T04:26:12.345Z  "pj:llm-wiki 進めろ"
  search  "$WIKI_ROOT"  --q "retry backoff 上限"  -> 2 pages: wiki/derived/retry.md, wiki/http.md
  read    wiki/derived/retry.md
  read    wiki/http.md  [subagent general-purpose]
  read    index.md  (not a page)
exchange 2  2026-12-03T04:30:01.002Z  "ありがとう"
  (no wiki reference)
summary: 1 of 2 exchanges referenced the wiki (search 1, pages read 2)
```

- **数えるもの。** 結果がエラーでない `search` の呼び出し（Bash または PowerShell）。ただし root の operand が別の wiki の絶対パスのものは除く（その wiki 自身の root は行から省き、変数や相対パスは書かれたまま見せる）。結果がエラーでない、この wiki のページの Read：`wiki/` の下の `.md` で `README.md` でないもの。サブエージェントの呼び出しも数え、`[subagent <type>]` が付く。
- **行に出すが数えないもの。** 失敗した Read（`(error)`）。ほかの保護領域のファイルの Read — `index.md`、`log.md`、`raw/` や `.qmd/` の下、`wiki/` の下でページでないファイル（`(not a page)`）。この plugin 自身の agent の呼び出し（`[llm-wiki:<agent>]`）。
- **出さないもの。** Glob、read-path guard が拒否した呼び出し、wiki のファイルを開いていてもほかのシェルコマンド（`cat`、`type`）、ほかの `llmwiki` の verb、MCP のツール、`/wiki-view` での閲覧、`SCHEMA.md` の Read。
- **往復。** `/wiki-file --last` の数え方と同じ：利用者が打ったメッセージ。サブエージェントの結果の通知、別のセッションからのメッセージ、slash command の包み、圧縮要約は往復を始めず、その後の呼び出しは直前の往復に入る。サブエージェントの呼び出しは、自分の prompt id の往復に入る。置けない呼び出しは別に出し（`exchange not determined`）、最初のメッセージより前に記録された呼び出しは `before the first exchange` の下に出す。
- **限界。** Claude Code のログだけ：Pi のセッション id には `NO-SESSION-LOG <id>`（exit 2）を返す。Claude Code がログを残している間だけ使える。パスはログに書かれたまま、ファイルを開かずに比べ、別の wiki root の中に入れ子になった wiki は区別しない。終了コードは、`NOT-A-WIKI` か `NO-SESSION-LOG <id>` で 2、使い方の誤りで 64。

### 検索 backend（任意の外部依存）— qmd

既定の query 経路は `index`：`llmwiki search <root> --q …` はページ本文の中身検索。query を
語（ASCII の語、カタカナの連なり、漢字の連なり）に切り、ページを、一致した語の種類数
（各語はそれが wiki 内でどれだけ少数のページにしか出ないかで重み付け）で順位付けし、
上位 k 件（既定 10）を一致行と節見出しつきで出力する。frontmatter、`wiki/README.md`、
`raw/` は検索しない — **外部依存なし・決定的**。使える語が 1 つも取れない query（たとえば
ひらがなだけ）は usage エラー（exit 64）。どのページにも当たらない query は stdout に何も出さず、
stderr に `[search] no page matched` を 1 行出す。大規模 wiki 向けに、外部のオンデバイス全文検索
エンジン **qmd（Quick Markdown Search、別途インストール・~GB のモデル）** に opt-in できる。wiki の
`SCHEMA.md` config で `search_backend: qmd` を設定すると、`search` verb が内部で qmd に
dispatch し、qmd の上位 k の ranked 結果を同じ出力の形（各ページに一致行つき）で返す。

- **opt-in かつ隔離。** qmd は同梱せず Python 依存も増やさない（`read/` 層が `qmd` CLI に
  shell-out する）。qmd の状態は全て `<wiki-root>/.qmd/` 配下（project-local、`wiki/`
  subtree のみ・`raw/` は index しない）。2 つの code ゲート（write allowlist・ingest
  transaction）は不変で、qmd はページを読むだけ。
- **正しさの境界。** qmd の各ヒットは `scan_pages`（page-ness の単一権威）を通す post-filter に
  掛けるため、`raw/` や `wiki/README.md` は決して cite されず、tier は依然パスで決まる（D22）
  — qmd が決めることはない。
- **`/wiki-reindex` で構築。** 一度（および大きな ingest の後に）実行して project-local index を
  構築/更新する（`qmd init` → `collection add wiki/` → `embed` → `update`）。書込は `.qmd/`
  配下のみ、冪等で、**`search_backend` が `qmd` でない、または qmd 未インストール時は no-op**
  （告知して exit、crash しない）。query 時に qmd が使えない場合、`search` は一行 loud-announce
  して index 経路へ degrade する — 同じ一行 degrade は query 途中の qmd エラーや
  空の結果（例：index が未構築）もカバーする。
- **query のコスト。** query は型付き document（`vec:` 1 行 ＋ term ごとの `lex:` 行）を
  `--no-rerank` で送るため、qmd の model を使う 2 段階（query expansion・reranking）を
  どちらも通らず、embedding model の load だけが残る。`lex:` 側は、`qmd update` が
  embedding 無しで index する以上、vector がまだ無い新規ページを見つけられる状態に保つ
  役割も持つ。query は 30 秒で頭打ちにし、超えたら index 経路へ degrade する。
  **index の構築は頭打ちにしない**：`/wiki-reindex` を省くとその構築が最初の query に載り、
  wiki の embedding が終わるまで inline で block する — 分単位で、上限なし。これは意図的で、
  ceiling を付けても速くはならず build を途中で中断するだけ。

### Lint — `/wiki-lint`

read-only。決定的な link / index グラフ検査（`llmwiki/lint/link_lint.py`、`llmwiki/core/wiki_index.py`、`llmwiki lint` として起動）に加え transcript 限定の型別 lint（v1）を実行し、優先順位付きの「next questions」リストを報告する。書込は一切しない。

transcript から書かれたページは decision の承認を引用しない。よって `FLOOR-VIOLATION` だけでは decision が未承認だったとは言えない：フラグを頼る前に、ページが指す raw の transcript（`raw/derived/…`）で承認を確かめる。

transcript decision floor の affirmative-token 判定（`AFFIRMATIVE_TOKENS`、`transcript_floor.py`）は**英語専用**。日本語の transcript では、現状すべての決定の候補がこのチェックに失敗し `FLOOR-VIOLATION` を発火する — floor は日本語コンテンツに対して事実上 inert であり、代わりに手動判断が必要になる。これは既知・受容済みの制限（日本語の肯定/否定は主に postfix であり、同じ token 方式では確実に検出できない）であり、不具合ではない。fail する方向は保守的（over-flag であり、false-admit ではない）に保たれる。

### 記事、日付つきの行、更新

transcript から作られるページ（`/wiki-file`、`/wiki-ingest-sessions`、pi-log）は、会話が扱った主題についての記事で、その会話を読んでいない読み手のために書かれる。規則はプラグイン自身のもの（`agents/wiki-ingest-extract.md` の節 *Transcript: write the wiki's articles*）で、各行は、いつ書かれたかを知らない人が後で読んでも正しいことを狙う：

- 今の状態の記述は現在形で、それが拠る日付を付ける — `(decided 2026-08-04)`、`(checked 2026-07-29 against duckdb 1.5.5)`。何を確かめたかと、会話が示していればその版かコミットも書く。示していなければ、版が分からないとページに書く。
- 対象領域で起きたこと（リリース、マージ、実施した対策、下した決定）は、日付で始まる箇条の行 `- YYYY-MM-DD: …` として過去形で書く。日付は、会話が述べていればそれ、無ければそのターンの見出しの日付（UTC）から取る：日本時間の 0 時〜9 時のターンは前日の日付になる。「昨日」を日付に直すことはしない。
- 検討して採用しなかった案は、決定のそばの独立した行に、採らなかったことと理由を書く。
- 作業が進むと正しくなくなること（次にやること、未解決のこと、今失敗していること）は書かない。プロジェクトのタスクに置く。会話の進み方は `raw/` とセッションログに残り、ページに入るのは、その主題の読み手が後で自力で見つけ直さなければならなくなる場合だけ。

`raw/` にある Claude Code の transcript の各ターンには、出どころを示す見出しが付く。見出しはコードがログのレコードの属性から決める：会話の人の側（レコードから分かる範囲で）は `**Human**:`、agent は `**Assistant**:`、そのほか subagent とそれに渡したもの、subagent の結果、別の agent セッション、harness が差し込んだ文、再生された会話は別の見出しになる。決定の承認として読まれるのは `**Human**:` のターンだけ。質問のダイアログ（`AskUserQuestion`）で返した承認は transcript に入らないので、これも承認として読まれない。決定を残したいときは、承認を自分の言葉で書く。Pi のセッションログにはこの属性が無い：Pi の user の message はすべて `**Human**:` と描かれ、引き継ぎで始めたセッションの最初の発話のように、人が打っていないものも含まれうる。

**更新は記事の編集。** `begin` は、その origin が書ける層に既にあるページの一覧を書く — projection origin（`/wiki-file`、`/wiki-ingest-sessions`、pi-log）なら `wiki/derived/`、`/wiki-ingest-docs` なら `wiki/derived/` 以外の `wiki/`。1 ページ 1 行（パス、題、最初の段落の先頭）で、そのファイルのパスを `catalog_path` として出力する。書込みを伴う 3 つのコマンドはすべてこれを Stage 1 に渡す。ソースが、記事のある主題に何かを足すとき、Stage 1 は新しいページではなくそのページの更新を提案する：現在形の記述は今の姿に書き換え、起きたことは日付で始まる新しい行として足し、既存の日付で始まる行はすべて残す。ソースとページが食い違うときは、日付の新しい方が今の姿で、古い方は「それまで何だったか」を述べる日付つきの行として残る。日付で決まらないとき（同じ日の 2 つの記述など）は両方を残し、食い違いを `contradictions` に挙げる。まとめ取り込み（`/wiki-ingest-sessions`）はセッションを開始時刻順に 1 本ずつ別のトランザクションで処理する。セッションは時間が重なりうるので、その順序はメッセージの順序ではなく、どちらの記述が新しいかは記述の日付で決める。

- **何を検査するか。** Stage 2 のすべての書込み — origin によらず、文書の取り込みを含む `apply-finish` と `ingest-apply` verb — で、更新が置き換えるページの日付で始まる行それぞれを、新しいページの中から探す。無い行があっても、それを理由に拒否はしない：エンジンは無い行を新しいページの末尾の見出し `## Earlier dated lines` の下に足し（ページの最後の見出しが既に `## Earlier dated lines` のときは、見出しを重ねずその下に足し）、行は旧ページでの順で、空白を正規化した形にして、そのうえでページを書く。行を足したページごとに stderr へ 1 行 `CARRIED history <page> <n> of <m>` を出す：旧ページの日付で始まる行 `<m>` 行のうち `<n>` 行が更新に無く、足し戻された、という意味。1 行も落ちなかったページには何も出さない。日付で始まる行とは、`YYYY-MM-DD` で始まる箇条（`-`、`*`、`+`）の行で、空白の違いは無視し、frontmatter とフェンスで囲まれたコードは数えない。`file` verb が書くページ（query の回答の filing）は Stage 2 を通らず、見られない。
- **何を検査しないか。** 上の書き方の規則のうち、書込み時にコードが強制するのは日付で始まる行の保持だけ（metadata と安全性の gate とは別）。しかも守るのはその行だけ：段落中の事実、表の行、見出しが更新で落ちても検出されない。日付で始まる行を言い換えた更新は、その行を落としたと判定されるので、ページには旧い行（`## Earlier dated lines` の下）と新しい行（更新が置いた場所）の 2 行が残る。箇条の記号、太字、文末の句読点、折り返しの違いだけでも言い換えと同じ扱いになる。更新がページを丸ごと置き換えたときは、日付で始まる行だけがページの末尾に残り、`CARRIED history` は `<n>` と `<m>` が等しい行になる — そのページを確かめる合図。足された行は元の節には戻されない。位置と順は比べないので、後の更新や手での編集で戻してよい。日付つきの行の訂正はページを手で直す。更新が正しいページを選んだか、2 つの記述のうち新しい方を選んだかも検査しない。`lint` は日付で始まる行を検査しない（前のページ内容が要る）。
- **既存の wiki。** 規則はプラグインと一緒に届くので、既存の wiki も変更なしでそれに従う。`SCHEMA.md` は書き換えられない。揃えたい管理者は `templates/SCHEMA.md` から新しい `transcript` 項目を写せる（任意 — 古い項目は使われない）。

### Promote — `/wiki-promote <wiki/derived/X.md>`

derived な synthesis ページを source tier へ昇格する（`wiki/derived/X.md → wiki/X.md`）。コード駆動の move ＋ inbound link-rewrite（`llmwiki/write/promote.py`）で、明示的な人間承認と contamination チェックでゲートされる。フローは read-only verb と write verb に分割される：`llmwiki declare`（Step1 解決値宣言）、read-only `llmwiki promote-check`（Step2 承認**前**の contamination preview、move しない）、`llmwiki promote`（Step3 move、承認**後**のみ）。derived から source tier への唯一の経路。

### View — `/wiki-view`

active な wiki のローカル HTML ビューアを起動する — `127.0.0.1` bind の HTTP サーバ（ポート `17330`、`llmwiki-view view --serve`、内部は `llmwiki/view/generate_wiki_view.py`、外部公開しない）が wiki の Markdown ページをオンデマンドで HTML にレンダリングし、`[[wikilinks]]` をページ間の navigable なリンクにする。read-only（wiki には書き込まない）。wiki-root は多スコープ resolver（`--root` > pj > workspace > CWD）で解決するため、CWD が wiki root である必要はなくなった。明示する場合は `--root <path>` を渡す。skill は実行中の session の id（`--sid`）を渡すので、pj は最後に state を書いた session ではなく、この session 自身の taskflow project で解決する。project が割り当てられていない session では pj を飛ばす。

- 表示対象は `wiki/` + `wiki/derived/` のみ。`raw/` は**公開しない**。
- 各ページに tier バッジ（**source** / **derived**）を表示し、ページは **tier-distinct**：同名の `wiki/X.md` と `wiki/derived/X.md` は別ページ。basename が両方に解決する `[[X]]` は**両方**を tier 明示のリンク（`X (source)` / `X (derived)`）として描画する。
- 対象ページが存在しない `[[link]]` は、区別される navigable でない「missing」リンクとして表示する。
- **untrusted なページ内容への防御**: ページ本文は untrusted なソースから ingest されるため、レンダリング後の HTML を `nh3` でサニタイズし（script / イベントハンドラ / `javascript:` URL を除去、wikilink markup は温存）、第二層として全応答に厳格な `Content-Security-Policy`（`default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:`）を付与する。`Host` ヘッダが loopback 名（`127.0.0.1` / `localhost` / `::1`）でないリクエストは 403 で拒否する（DNS rebinding 対策）。
- **排他的ポート bind**: ポートが使用中の場合は起動を拒否する（`allow_reuse_address` 無効）— 別 wiki を配信する stale な viewer に静かに相乗りせず、bind エラーで「旧 viewer を停止するか `--port <other>` を指定せよ」と明示する（相乗りするとブラウザ接続の一部を stale 側が応答し、誤った wiki が表示される）。
- 起動時に URL ＋ ページ数を出力する（`[wiki-view] serving <N> pages at http://127.0.0.1:17330/ ...`）。停止は専用の **`/wiki-view-stop`** スキルで行い、ポート 17330 の listener をクロスプラットフォームに kill する：POSIX では `pkill -f "llmwiki-view view --serve"`、Windows/Git Bash では MSYS の `pkill` が native な `uv`/`python` プロセスを終了できないため `netstat -ano | grep ":17330 " | grep LISTENING | tr -d "\r" | sed "s/.* //" | sort -u | xargs -r -I{} taskkill //F //PID {}` でポート起点に kill する。非既定ポートで起動した場合は `/wiki-view-stop` に `--port <n>` を渡す。

## 設定とデフォルト（D3–D5）

config は `SCHEMA.md` frontmatter（wiki-local）にあり、Claude Code の設定機構ではなくプラグイン自身のスクリプトが読む。各軸は独立に解決され、優先順は **prompt-explicit > wiki-local config > built-in default**（D4）。あらゆる書込の前に、解決値とその出所を一行で宣言する（D5）。built-in default：

| キー | デフォルト | 意味 |
|---|---|---|
| `activation_scope` | `scoped` | INERT — この値によって挙動が変わるコードは無い。`.llmwiki` マーカーが解決されれば wiki は有効になり、セッション単位の抑止は `wiki:off` |
| `read_grounding` | `implicit` | INERT — この値によって挙動が変わるコードは無い。hook は常に implicit の read-grounding 文を注入する |
| `write_mode` | `explicit` | 書込適用前に確認（D3）。`implicit` は確認を省略し、セッション冒頭で loud に告知 |
| `write_autocommit` | `auto` | INERT — エンジンは git を一切呼ばない。config 安定性のため保持 |
| `override_scope` | `operation` | prompt override は 1 操作に適用。`session` で sticky |
| `apply_fanout_k` | `10` | touch ページ ≤K はインライン、>K で per-cluster fan-out（D23） |
| `max_count` | `100` | 書込数 budget：per-apply-worker のページ上限、かつ ingest 粒度のゲート — touch 総数がこれを超えると human gate へエスカレート（F2） |
| `max_bytes` | `10485760` | write session あたりの書込サイズ budget（10 MiB）。超過は human gate へエスカレート |
| `search_backend` | `index` | query 読取経路：`index`（既定・外部依存なし）または `qmd`（opt-in の外部全文検索 backend） |
| `qmd_bin` | `qmd` | PATH で解決する qmd バイナリ（`search_backend=qmd` の時のみ使用） |
| `qmd_page_threshold` | `100` | wiki のページ数がこれを超える時のみ qmd を使う（以下は index 直） |

ingest のジャーナル checkpoint は毎回取得する（D14）：`write_mode` は「書込適用前に確認を出すか」のみを制御する。ただし 3 つの確認はこれに依存しない：`/wiki-file --whole-session` のページのプレビュー、`/wiki-ingest-sessions --refile` の確認、wiki-query の filing で内容を作らなければならなかったときの承認。エンジンは git に commit することはない。

`max_bytes` は書込ごとではなく**累積**で強制される：fan-out した ingest（`apply_fanout_k`）では、同一トランザクション内の全 cluster を跨いで byte 累計が引き継がれるため、各 cluster が個別には上限内でも合算で budget を超える fan-out は拒否される（`REJECTED budget`、トランザクション全体がロールバック）。同じ budget は直接のページ書込（`file` verb。例：query 回答の filing）にも掛かり、ハードコードの default ではなく wiki の設定済み `max_count`/`max_bytes` を使う。

## ファイル構成

```
plugins/llm-wiki/
  .claude-plugin/plugin.json   # manifest: name / description / version / author.name
  hooks/
    hooks.json                 # UserPromptSubmit -> wiki_marker_inject.py; PreToolUse (Grep|Bash|PowerShell) -> wiki_read_guard.py; PostToolUse (Write|Edit) -> wiki_note_offer.py; PostToolUse (Agent|Task) -> wiki_sweep_capture.py
    wiki_marker_inject.py      # active wiki を解決 -> "wiki-active" ＋ "active wiki:" 行 ＋ search コマンドを注入。dormant 時は silent
    wiki_read_guard.py         # wiki の中身への Grep / grep / rg / findstr / Select-String を拒否し search コマンドを示す。fail-open
    wiki_note_offer.py         # specs/ か investigations/ に project note が保存された後（pj scope、主スレッド、ノートごとにセッションで 1 回）に /wiki-file の 1 行の提案を促す。fail-silent
    wiki_sweep_capture.py      # sweep の Stage subagent が返った後、その返答を sweep-next が登録したパスへ保存する（標準ライブラリのみ。fail-open）
  agents/
    wiki-ingest-extract.md     # Stage1 extract（tools: Read。書込ツールなし）
    wiki-ingest-apply.md       # Stage2 apply（page manifest を執筆・書込ツールなし）
    wiki-lint.md               # read 中心の lint subagent
  skills/                      # ユーザー向けエントリは全て skill（bare /wiki-*。plugin 名前空間 prefix なし）
    wiki-ingest-docs/SKILL.md     # /wiki-ingest-docs （ドキュメント ingest。単一ファイル / glob / ディレクトリ）
    wiki-file/SKILL.md            # /wiki-file （実行中セッションの直近の往復、または --whole-session を filing。source/kind/cutoff 固定）
    wiki-ingest-sessions/SKILL.md # /wiki-ingest-sessions （Path B：解決されたセッション集合の cc-log セッションを ingest）
    wiki-init/SKILL.md            # /wiki-init（対話的に scope 選択 -> llmwiki init）
    wiki-lint/SKILL.md            # /wiki-lint（read-only lint ディスパッチ）
    wiki-promote/SKILL.md         # /wiki-promote（derived -> source）
    wiki-query/SKILL.md           # query skill（search での引き方と結果の読み方）
    wiki-reads/SKILL.md           # /wiki-reads（利用者起動：セッションが読んだ wiki の検索とページを往復ごとに表示。報告はコードが作る）
    wiki-reindex/SKILL.md         # /wiki-reindex（任意の qmd 検索 index を再構築。.qmd/ のみ）
    wiki-view/SKILL.md            # /wiki-view（ローカル HTML ページビューアを起動）
    wiki-view-stop/SKILL.md       # /wiki-view-stop（ビューア停止。ポート 17330 をクロスプラットフォームに解放）
  llmwiki/                     # path-import されるパッケージ（install 不要）。決定的エンジン
    __init__.py                # version ＋ 公開 re-export
    cli.py                     # verb dispatch（branch-local lazy import で read-only profile を強制）
    core/                      # 単一権威・dep-free
      wiki_index.py marker.py config_resolver.py wiki_root_resolver.py wiki_log.py content_hash.py wiki_toggle.py note_offer.py read_guard.py catalog.py history.py   # wiki_toggle: per-session wiki:on|off 状態；note_offer: project note 保存後の /wiki-file 提案を判定し per-session の状態を持つ；read_guard: wiki の中身への Grep / Bash / PowerShell 検索を判定し、コマンド中の llmwiki の呼び出しを一覧にする（reads 用）；catalog: begin が Stage 1 向けに書く既存ページの一覧；history: 更新が落とした日付つきの行を足し戻す
    write/                     # allowlist write ゲート ＋ promote
      write_tool.py transaction.py promote.py
    ingest/                    # duckdb
      ingest_driver.py frontends.py redaction.py transcript_floor.py
      sweep.py                   # sweep-start / sweep-next：sweep の状態ファイル、項目のループ、カウンタ、質問、要約
      cc_log_project.py ledger.py cc_views.sql   # fork 対応 cc-log projector ＋ turn-hash dedup ledger ＋ vendored SQL views
      cc_reads.py                # 標準ライブラリのみ（duckdb 不要）：CC セッションログに記録された wiki の検索とページの Read を往復ごとに出す（reads verb）
    read/                      # dep-free な読取経路（qmd は外部 CLI の shell-out で、Python 依存ではない）
      query.py qmd_search.py
    lint/   link_lint.py       # graph/index lint
    view/   generate_wiki_view.py  # ローカル HTML ビューア（markdown）
    init/   wiki_init.py       # wiki 初期化
  bin/                         # CLI entrypoint（PEP 723 で依存宣言・uv run）
    llmwiki                    # dep-free: resolve-root scan-pages search file declare promote-check promote lint init marker-detect ingest-apply floor-check reindex reads
    llmwiki-ingest             # duckdb:   ingest {begin|plan-fanout|finish|apply-finish|abort|enumerate|session-plan|project-batch|project-batch-cleanup|sweep-start|sweep-next}
    llmwiki-view               # markdown: view --serve
  pyproject.toml               # version / requires-python / extras(doc)。runtime は install しない
  templates/                   # 新しい wiki インスタンスの初期化元
    .llmwiki SCHEMA.md index.md log.md raw/ wiki/
```

## ライセンス

[MIT](../../LICENSE)
