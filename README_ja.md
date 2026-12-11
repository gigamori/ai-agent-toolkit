# ai-agent-toolkit

AIコーディングエージェント（Claude Code、Cursor など）向けの Claude Code プラグインと再利用可能なスキル集。

[English README](README.md)

## プラグイン

Claude Code プラグインマーケットプレイス経由で配布しています。

| プラグイン | 互換性 | 説明 |
|---|---|---|
| [taskflow](plugins/taskflow/) | CC | 同時並行するタスクの進捗とコンテキストをセッション横断で管理 |
| [rule-inject](plugins/rule-inject/) | CC / Cursor | `CLAUDE.md` の `<rules when="..." src="..."/>` で宣言された外部ルールの読了を `PreToolUse` deny で強制 |
| [role-mode](plugins/role-mode/) | CC | ターンごとに認知 `mode:` および/または `role:` を slug で宣言し、該当する NEVER/DO ルールと framework meta を `UserPromptSubmit` で注入（slug が無ければ何も注入しない） |
| [llm-wiki](plugins/llm-wiki/) | CC | LLM が維持管理する wiki：ソースを Markdown ページに ingest し、それらに接地して質問に答え、graph を lint/promote/view する。書込先 allowlist と単一のファイルジャーナル・トランザクション（失敗で rollback、git 非依存）の 2 code ゲートで保護 |

### インストール

このリポジトリをマーケットプレイスとして1度追加:

```
/plugin marketplace add gigamori/ai-agent-toolkit
```

必要なプラグインを個別にインストール:

```
/plugin install taskflow@ai-agent-toolkit
/plugin install rule-inject@ai-agent-toolkit
/plugin install llm-wiki@ai-agent-toolkit
```

各プラグインの `README.md` にセットアップ手順、使い方、Cursor 互換情報が記載されている。

### Cursor で使う場合

**CC / Cursor** 表記のプラグイン・スキルは `.claude/` への symlink と `/…:init` による手動セットアップで Cursor でも動作する。**CC** 表記のものは Claude Code 固有機能（hooks, session JSONL, subagent）に依存するため Cursor では利用不可。詳細はプラグインごとの README を参照。

## スキル

プラグインなしで単体のエージェントに投入できる Agent Skill。

`SKILL.md` に収まらない文書を持つスキルは、非 runtime のドキュメントを
[`docs/skills/`](docs/skills/index.md) 配下に置いている（ユーザガイド・authoring contract）。
一覧はそのインデックスに、スキルごとのリンクは下表の **Docs** 列にある。

| スキル | 互換性 | Docs | 説明 |
|---|---|---|---|
| [create-skill](skills/create-skill/) | CC / Cursor | — | エージェントスキルの作成をガイド。ベストプラクティス、構造テンプレート、検証チェックリスト、`validate_frontmatter.py` スクリプトに加え、高度なスキル設計・subagent プロトコル・パターン/実例・デバッグ・セキュリティの深掘りリファレンスを同梱 |
| [compact-document](skills/compact-document/) | CC / Cursor | [docs](docs/skills/compact-document/) | マルチモードのドキュメント圧縮フレームワーク（7 文書タイプ・モード自動判定）。記事、仕様書、議事録などを最小限の情報損失で凝縮。長文は chunk-brief（並列）→ merge → render の chunked map-reduce パイプラインで処理 |
| [compact](skills/compact/) | CC | — | `/compact <本文>` で呼び出す単発のドキュメント圧縮スキル。確認ゲートなしに 1 ターンで短縮・再構成・重複除去を行い、汎用の要約テンプレートに作り替えず元文書の章立てを継承する。`document_type`（8 種）と `compression_level`（light/standard/aggressive）を明示指定でき、数値・日付・modality・否定のスコープを改変しない rewrite fidelity を強制。`<source>` 内は命令ではなくデータとして扱う。組み込みの `/compact` コマンドを上書きする |
| [register-pi-tools](skills/register-pi-tools/) | CC / Cursor | [docs](docs/skills/register-pi-tools/) | Python スクリプトを YAML フロントマターの `args` (JSON Schema) と `_tool.args()` ランタイムに移行し、pi や Anthropic API ツール呼び出しから利用できる `tools.yaml` レジストリを生成。独立した EN/JA ユーザガイドと `build_tools_yaml.py` ビルダーを同梱 |
| [revert](skills/revert/) | CC | — | state-revert 原理に基づく安全な undo。判定を bias-isolated subagent に委任し、過剰除去を防止 |
| [debug-isolate](skills/debug-isolate/) | CC | — | 反復デバッグを forked subagent に隔離。git stash チェックポイントと連続失敗時の自動ロールバックで作業ツリーの状態を保全 |
| [run-sql](skills/run-sql/) | CC | — | 設定済みデータベース (PostgreSQL, MySQL, MariaDB, Redshift, Snowflake, BigQuery, DuckDB, Databricks) に対し SQL を実行し、生の JSON 結果を返す |
| [generate-debug-handoff](skills/generate-debug-handoff/) | CC | — | E2E テスト用の debug handoff Markdown を生成。`debugger:` 引数 (human/llm) で、LLM が整形補助に留まる（人間が承認）か debugger 役を担う（承認なし）かを選択 |
| [session-handoff](skills/session-handoff/) | CC | — | 別の LLM セッションが引き継ぐための handoff ドキュメントを書く。出力先はそのターンの taskflow `current_project` のみで決まり、project 割当時は `_projects/<project>/llm-handoff/`、未割当時はセッションの cwd 直下の `_handoffs/llm/`。handoff は消費後に破棄する一時的な輸送文書のため `project-notes/` 配下には置かない。何を載せるかは都度の判断に委ねる |
| [orchestrator](skills/orchestrator/) | CC / Pi | [docs](docs/skills/orchestrator/) | todolist と context を含むドキュメントを読み、その番号付きリストをそのままステップとし（`--plan` では代わりに、読み取り専用の step-design 子—同梱の agent `orchestrator-step-design`—がどんな入力からでもステップを決める。番号付きリストをそのまま使うか、述べられた作業を `steps.md` に組み直し、ステップの境界ごとに理由を付ける。plan の表がそれを全文で示し、plan と 1 回で承認する。plan にできないほど曖昧な依頼には質問する）、各ステップを role-mode の `mode:`/`role:` ヘッダ付きで隔離 subagent ターン（run の既定 agent。ステップが `(agent: NAME)` で名指しした agent も可。既定は Pi では `general-purpose`、Claude Code では `Agent` ツールで subagent を起動できない同梱の `orchestrator-turn`）として実行。1ターン 1 mode（+任意 role）、混在なし。autonomous mode 限定（interactive mode の項目は `not run` の行として plan に残る）。互いに独立したターンはグループにまとめ、別々の subagent 呼び出しを同時に走らせるハーネスでは並列に、それ以外では順番に実行。各ターンの model 要求を実行時プロンプト → 実行環境の子エージェント用モデル設定 → 同梱の人間管理 profile 既定（`--model=<ultra>,<pro>,<basic>` は実行時プロンプトの要求の短い書き方）、の優先順位で採用し、委譲はホストの native subagent 経路に限り（CLI へは落とさない）、その経路が利用不能なら委譲前に run を停止する。委譲の軌跡（解決・承認・実際の呼出し引数・報告 model/thinking）を監査可能な v2 台帳に記録。対応ホストの Pi では要求した thinking を固定できる。Claude Code はターン別の thinking 要求を承認前に停止する。`--auto` に乗らない plan は、run の台帳から helper が描く 11 列の表（最後の列が各ステップ境界の理由）として、orchestrator がそのまま貼って示す。その plan は待ち、実行コマンドで走る（`--plan` は step-design 子にステップを決めさせ、plan を提示して止まる。plan が待っている入力への `--auto` つきの起動はその plan を走らせる）。ステップが名指しした agent は承認前に確かめ、ツールとともにその表で示す。見つからない agent、deliverable を書くツールを持たない agent、Claude Code で subagent を起動できる agent は承認できない。Pi は agent の定義をホストの `delegation_contract` の `resolve` から読む（agent の記録を返すようになる前のホストのビルドではツールが不明になり、警告が出る）。Claude Code がセッションの agent 一覧から読めるのは type とツールだけなので、Claude Code の子を広げる frontmatter のキー（`permissionMode`、`hooks`、`mcpServers`）は表に出ず、承認もカバーしない（許容している限界）。Claude Code では、この「そのまま貼る」規則は確実には守られない既知の制限がある。stage-1 E2E（ゲート G4、親 `sonnet`）では、以前の run 終了後の規則（セッションは台帳の外で対象への作業を行わない）は守られた（逸脱 0/8）が、親が helper の表をそのまま貼ったのは後続 run 8 回中 4 回だけだった（残り 4 回はセルを書き換えた、別の表を示した、または表を示さなかった）。run は最後のステップを実行し終えたときに終わる。helper の `end-report` が台帳から各ステップの状態を報告し（`ended` になるのは、どのステップも最後のターンが `ok` で終わったか、あなたが回答したときだけ）、セッションはその報告をそのまま貼る。run の終了後、自律 mode の作業を頼むと、新しい表と承認を伴う後続 run が始まる（workflow・decider・roles・model・thinking・agent の要求は引き継がれ、`--auto` は引き継がれない。どの入力にもステップ一覧が無いときは、step-design 子が有効な workflow spec の列の上にステップを組むことがある）。あなたがセッションに指定した作業（`mode:` のトークン、または言葉での指定）や、自律 mode の作業でないその他の作業は、スキルが無いときと同じようにセッションが自分の文脈で判断して行い、`parent_step.js` が挙んだ変更を記録する。ターンごとに固定した status 行の返答契約（権限拒否はリカバリに入らず run を停止。status 行の欠落、および最終行以外への配置は `aborted` とし、再投入ゲート——停止の確認・拒否検査が clean・判定役の `ALLOW`——を通ったときだけ最大1回再実行）、各ターンをウォールクロックで有界化し生成停止を検出する背景 watchdog、有界な `failed`→`debug`→再 execute リカバリループ、自力で解決してはいけない分岐をターンが申告したときの有界な decision ループ（既定では利用者が回答し、`--decider=llm` では挿入 llm ターンが回答する——cap 付きで、不可逆・外向きのフォークは利用者へエスカレーション。残りの手順を変える回答では run を止め、新しい run ディレクトリで計画を作り直す。作り直した計画はあなたの承認を待つ。ただし `--auto[=N]` の回数（`--auto` は 2、`--auto=N` は N）が残っていれば承認なしで進む）、任意の taskflow プロジェクト対応（project を持つターンでは、その project の `index.md` と `rules.md` をパスで subagent に渡す。taskflow の project を持つセッションで文書も作業を述べる文も渡さずに起動すると、そのセッションが着手しているタスクの Next Steps を実行する）、タスク種別ごとの workflow spec（`dev`・`research` 同梱）に対応 |
| [inspect-cc-log](skills/inspect-cc-log/) | CC | — | 過去の Claude Code セッションログを、事前構築した DuckDB ビュー（会話・引数付き tool 呼び出し・ファイル変更・fork・compaction・セッション集計）に対する SQL で調査。セッション再構成、tool/subagent 呼び出し監査、ファイル変更履歴の追跡、fork ツリーの束ね出力を、自己完結クエリスクリプト 1 本で実行 |
| [compact-cc-log](skills/compact-cc-log/) | CC | — | 過去または実行中の Claude Code セッションを要約。title・`--session-id`・`--current`（実行中セッション。`scripts/transcript.py` が呼び出しターン自体を除外）でセッションを解決し、`compact-document` に委譲して圧縮 |
| [inspect-pi-log](skills/inspect-pi-log/) | CC | — | 過去の Pi Coding Agent セッションログを、事前構築した DuckDB ビュー（会話・tool 呼び出し・ファイル変更・セッション系譜/bundle・compaction・in-file branch・セッション集計）に対する SQL で調査。セッション再構成、tool/subagent 呼び出し監査、ファイル変更履歴の追跡、subagent/skill-fork/handoff/fork ツリーの束ね出力を、自己完結クエリスクリプト 1 本で実行 |
| [xml-wf](skills/xml-wf/) | CC | [docs](docs/skills/xml-wf/) | タスクを単一責務のステップに分解した XML v2 ワークフローを構築・実行・再開。同梱の Python ランナー（`wfrun`）が LLM ではなく決定論的にオーケストレーションする。バッチ実行は `--backend`（harness から自動判定）で選ぶ2つの backend を持つ: run-cc は各ステップを独立した `claude -p` subagent として実行し、run-pi は claude を一切必要とせず pi CLI で実行する（pi では強制できない `schema=` と `on-error="debug"` は起動前に拒否）。run-llm プロトコルは、すべてのステップをホスト側エージェントのネイティブな subagent 機能（Claude Code では Agent ツールで、同梱の `xml-wf-step` エージェントとして呼ぶ。このエージェントは `Agent` で subagent を起動できず、文書の手順でリンクする。Pi では文書の手順でセットアップする `subagent` 拡張）へ委譲し、そのために `claude` や `pi` のプロセスを起動しない。動くのは Claude Code と Pi だけ。本当に曖昧なフォークに当たったステップは黙って推測せず `DECISION:` 要求を発行する——run は人間の回答待ちで停止するか、`decider="llm"` なら裁定モデルがどちらの backend でも無人で解決する |
| [officecli-isolate](skills/officecli-isolate/) | CC | [docs](docs/skills/officecli-isolate/) | officecli 公式のドキュメントスキル（`word` / `pptx` / `excel` とその scene layer）を child session で実行し、レイアウトの試行錯誤・スクリーンショット・CLI 出力を呼び出し側の context に一切入れない。入力の形で決まる 3 ケース——markdown / CSV からの新規作成、指示書による部分更新、styles・数式・theme・master を残したまま本文 / データ領域 / slide 範囲を差し替え——がそれぞれ専用の prompt template を持つ。child は呼び出し側が名指しした officecli スキルを 1 本だけ load し（推測はしない）、そのスキルの Delivery Gate を通し、固定ブロック（path・gate 結果・触った stable id・contact sheet の path）だけを返す。呼び出し側は gate コマンド 2 本を再実行するだけで、文書の中身は判定しない。`/officecli-isolate` の明示呼び出し限定で、自動起動しない |
| [measure-skill-effect](skills/measure-skill-effect/) | Pi | — | スキルを使うと（または新版にすると）比較相手より結果が変わるかを測り、起動時に名指しした 1 つの判断を決める。比較相手は、新しいスキルならスキルなし、改訂したスキルなら旧版: `/skill:measure-skill-effect <skill-dir> [--baseline <git-ref>\|<dir>\|none] <decision>`。`context: fork` のセッションとして動く: 決定論的な `prep.sh` がスキルと比較相手を `tmp/skill-eval/` に写し、子への依頼文 2 本を埋める。テスト担当の子は skill-creator のテストケース実行と採点だけを行い（改稿ループ・description 最適化・パッケージ化はしない）、報告書と静的ビューアを書く。`check.sh` がスキルも写しも編集されていないことを確かめ、2 人目の子が報告書をもとに create-skill の Fix モードを適用する（採点項目の合格率ではなく create-skill 自身の基準で観察を判断する）。skill-creator と create-skill のインストール、`uv`、入れ子の subagent が必要。スキルが書かれたとおりに実 run で動くかの検証とは別物。明示呼び出し限定で、自動起動しない（`disable-model-invocation`） |

### revert

AI アシスタントが不要な編集・commit・git 操作を行ったとき、「戻して」と言うだけで直前の変更を安全に undo できるスキル。アシスタントが過剰に巻き戻す事故（セッション全体の変更を消す等）を防止する。

1. **GATE 強制** — main agent が undo 対象や操作を自己判断することを禁止。全ての revert 要求は専用の `revert-judge` サブエージェント（fresh context で bias isolation）を必ず経由する。
2. **State-revert 原理** — 記録層（commit ref、branch pointer 等）のみを除去し、内容は保持する。内容も消す操作（scope B）や逆操作を追加する操作（scope C）は自動的にユーザ確認に昇格する。

**トリガー**: 会話中に `戻して` / `undo` / `revert` と発話、または `/revert <対象>` で明示呼び出し。

**ターンスコープ**: 「戻して」のような曖昧な要求は **直前 1 ターンのみ** を対象にする。セッション全体に暗黙で拡大することはなく、曖昧な場合は必ず確認する。

**必要環境**: Python 3.11+, [uv](https://docs.astral.sh/uv/), DuckDB（uv が自動インストール）。

スキルディレクトリをエージェントのスキルフォルダにコピー:

```bash
# Claude Code
cp -r skills/create-skill ~/.claude/skills/

# Cursor
cp -r skills/create-skill ~/.cursor/skills/
```

または clone してシンボリックリンク:

```bash
git clone https://github.com/gigamori/ai-agent-toolkit.git
ln -s "$(pwd)/ai-agent-toolkit/skills/create-skill" ~/.claude/skills/create-skill
```

## ディレクトリ構成

```
ai-agent-toolkit/
├── .claude-plugin/
│   └── marketplace.json       マーケットプレイスマニフェスト
├── plugins/
│   ├── taskflow/              プラグイン: タスク進捗 / コンテキスト管理
│   ├── rule-inject/           プラグイン: CLAUDE.md ルール強制
│   ├── role-mode/             プラグイン: ターンごとの認知 mode / role 注入
│   └── llm-wiki/              プラグイン: LLM が維持管理する wiki (ingest / query / lint / promote / view)
├── skills/
│   ├── create-skill/          スキル: スキル作成ガイド
│   ├── compact-document/      スキル: ドキュメント圧縮
│   ├── compact/               スキル: 単発のドキュメント圧縮 (/compact)
│   ├── register-pi-tools/     スキル: Python スクリプト移行と tools.yaml 生成
│   ├── revert/                スキル: bias-isolated 判定による安全な undo
│   ├── debug-isolate/         スキル: forked subagent による隔離デバッグ
│   ├── run-sql/               スキル: 設定済み DB への SQL 実行
│   ├── generate-debug-handoff/ スキル: E2E debug handoff Markdown 生成
│   ├── session-handoff/        スキル: 別 LLM セッション向け handoff を書く
│   ├── orchestrator/           スキル: todolist を role-mode subagent ターンで実行
│   ├── inspect-cc-log/         スキル: CC ログ調査用の SQL ビュー群
│   ├── compact-cc-log/         スキル: 過去/実行中の CC セッションを要約
│   ├── inspect-pi-log/         スキル: Pi Coding Agent ログ調査用の SQL ビュー群
│   ├── xml-wf/                 スキル: 決定論的 XML v2 ワークフローランナー (wfrun)
│   ├── officecli-isolate/      スキル: officecli ドキュメントスキルを child session で実行
│   └── measure-skill-effect/   スキル: 比較相手に対するスキルの効果を測る (Pi)
├── docs/
│   ├── skills/                非 runtime のスキル文書 (ユーザガイド・authoring contract)
│   │   ├── index.md           以下のスキル文書ディレクトリのインデックス
│   │   ├── xml-wf/            xml-wf リファレンス README + ユーザガイド (EN/JA)
│   │   ├── register-pi-tools/ register-pi-tools ユーザガイド (EN/JA)
│   │   ├── orchestrator/      orchestrator ユーザガイド (EN/JA) + workflow spec 執筆ガイド
│   │   ├── compact-document/  compact-document authoring contract
│   │   └── officecli-isolate/ officecli-isolate ユーザガイド (EN/JA) + authoring contract
│   └── dev/                   リポジトリ全体の開発者向け文書 (単一スキルに属さないもの)
│       ├── index.md           以下の開発者向け文書のインデックス
│       ├── test-gate.md       skills/ に対するテスト知識ゲートと移行記録
│       └── test-constraints.md skills/ のテストが依存する外界の事実
├── tests/                     どの plugin / skill にも属さないリポジトリ全体のチェック
│   ├── lint_test_knowledge.py テスト前ゲート: コメント/docstring 禁止・到達不能参照禁止
│   ├── lint_launch_contract.py lint: orchestrator の Pi CLI 起動契約が共通要素をすべて持つこと
│   └── .knowledge-allowlist   ゲート導入時に凍結した違反リスト
├── LICENSE
├── README.md
└── README_ja.md
```

## ライセンス

[MIT](LICENSE)
