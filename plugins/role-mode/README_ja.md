# role-mode

ユーザーが各ターンで `mode:<name>` および/または `role:<value>` slug をプロンプトに含めると、framework ヘッダ（role の有無で選ばれる2変種のうち1つ。詳細は[注入される内容](#注入される内容)参照）+ 現在の Role/Mode 宣言 + 該当 mode ルール + 共通ルールが `UserPromptSubmit` hook で会話に注入される Claude Code プラグイン。どの slug も無いときは **何も注入されず**、プラグインを入れていない素の LLM 挙動と完全一致する。

role slug は実運用ではほぼ指定されないため、`mode:` のみのターンには role-less ヘッダ変種が注入される — 考える理由の無い Role 軸のテキストを一切見せない。

**Claude Code 専用**。Cursor は **非対応**：Cursor の `beforeSubmitPrompt` hook は continue/block しか返せず context 注入機構を持たない。注入可能な hook は `sessionStart` のみで、これは会話開始時 1 回だけ発火するためターンごとの slug-based 注入と原理的に両立しない。

[English README is here](README.md)

## これが解決する問題

汎用的な LLM 応答は scope が曖昧になりがちで、同じプロンプトの中で「探索」「計画」「実行」が混ざることがある。role-mode はユーザーがターンごとに 1 つの認知フレームを選んで LLM をそこに縛る：

- `mode:survey` → 事実収集のみ、提案しない
- `mode:plan` → 手順を構造化、最終成果物は作らない
- `mode:execute` → 計画通りに実装、scope 拡張禁止
- `mode:debug` → 欠陥を前提にせず、要件と照合して失敗の原因を追う
- ... 等

slug は opt-in / per-turn。slug 無しのときプラグインは不可視。

## インストール（Claude Code）

### plugin marketplace 経由（推奨）

```
/plugin marketplace add gigamori/ai-agent-toolkit
/plugin install role-mode@ai-agent-toolkit
```

### ローカル（開発・テスト）

```bash
claude --plugin-dir ./plugins/role-mode
```

別途 `init` ステップは不要。プラグインを有効化した時点で `UserPromptSubmit` hook が動作し、slug は自動検出される。

## 使い方

### Slug 構文

```
mode:<name>
mode:<name>/<seg>...
role:<value>
role:"<value>"
```

`mode:` と `role:` は両方とも optional。少なくとも片方が存在すれば hook が発火。各 prefix とも入力中の **最初の出現** を採用、それ以降は無視。位置は自由（行頭 / 空白の直後）。taskflow の `pj:` と同方式。prefix のマッチは case-insensitive。

次の2種類の入力は発火しない:

- **backtick で囲まれた slug** — `` `mode:execute` `` は言及であって呼び出しではない。インラインコード span は検出前にマスクされる（単一行 span のみ）
- **システム生成ターン** — task-notification マーカー（`<task-notification>` / `[SYSTEM NOTIFICATION - NOT USER INPUT]`）を含む入力は、バックグラウンドタスク／subagent の完了通知が user ターンとして中継されたもの。その中の slug はエージェント出力の引用なので、hook 全体をスキップする（stderr に `role-mode: skipped` の1行を出す。verbose の hook ログで確認できる）。subagent の返答が自分のモード規則を引用しただけで呼び出し元セッションがそのモードに切り替わる、という実測済みの注入経路を塞ぐ

#### `mode:<name>`

- `<name>` は `[A-Za-z][A-Za-z0-9_-]*`。captured 値は lowercase 正規化
- 未知の mode 名は黙って無視（失敗・警告なし）
- mode alias：`verify` は `debug` に解決、`implement` は `execute` に解決。**ユーザーが選んだ alias は表示 `mode:` 行にそのまま保持**され、ルールファイル lookup のみ正規名を使う

#### `mode:<name>/<seg>...`

mode 名の後に `/` 区切りの segment を1つ以上足すと、そのターンを `general-purpose` subagent に委譲する宣言になる — 複雑なタスク、またはメインセッションに中間コンテキストを残したくないタスク向け。

- 各 segment は `[A-Za-z0-9_.-]+` にマッチし、**検証なしでそのまま echo**される — hook は segment の意味を一切解釈しない。意味づけは全て LLM が [`prompts/modes/_subagent.md`](prompts/modes/_subagent.md) を読んで行う。このファイルは suffix segment が1つでもあるとき、mode ファイルに加えて注入される
- `subagent` — モデル指定なしで委譲
- それ以外の segment — 委譲先のモデル名／alias 指定として解釈される
- suffix segment は mode 名なしでは書けない（`mode:<name>/<seg>` の形のみが有効。`mode:/subagent` 単独は一致しない）
- suffix が無ければ何も変わらない — 従来どおりのターンが走る

```
mode:survey/subagent 夜間ビルドが不安定な原因を調査して
mode:execute/opus 設計ノート通りに修正を適用して
mode:execute/subagent/opus マイグレーションを隔離環境で実行して
```

#### `role:<value>`

- `<value>` は free-form（マルチバイト・スペース可）。verbatim 保持（case folding なし）
- 終端ルール 3 種、優先順：
  - **引用形** `role:"<value>"` → ダブルクォート内をそのまま捕捉。値内に literal `mode:` / `pj:` 等を含めたいときに使用
  - **非引用、次 slug** → ` mode:` または ` pj:` で停止
  - **非引用、行末 / EOF** → 改行または入力終端で停止
- 空 quote（`role:""`）は role なし扱い

例：

```
mode:plan auth リファクタの移行手順を設計して
pj:harness-modes mode:execute 設計ノート通りに scaffold を実装して
mode:debug role:厳格なコードレビュアー、セキュリティ重視で挙動を批判的に検証する
このコードを見て
role:"senior backend engineer" mode:debug この race condition を調査して
まずリポジトリ調査をして、その後 mode:survey で API 契約を一覧化して
```

### エスケープトークン

slug をリテラルとして書きたい場合（注入を起動せずに）、対応するエスケープトークンをプロンプトの任意の位置に含める：

| トークン | 効果 |
|---|---|
| `nomode` | このターンの `mode:` 検出をスキップ |
| `norole` | このターンの `role:` 検出をスキップ |

両方を組み合わせることも可能。例：プラグイン自体を話題にしながら mode を発火させない場合：

```
nomode norole — mode:plan と mode:execute の違いは何ですか？
```

### 利用可能な mode

| Mode | Aliases | こんなときに |
|---|---|---|
| `mode:ask` | | 単一質問への直接的・根拠付きの回答が欲しい |
| `mode:discuss` | | 専門家としての意見、結論に向けた議論が欲しい |
| `mode:brainstorm` | | 評価・根拠抜きで多様なアイデアが欲しい |
| `mode:organize` | | 散らかった考えを構造化したい |
| `mode:explain` | | 自分の知識レベルに合わせて、既知の知識から概念や仕組みを教えてほしい |
| `mode:survey` | | 事実収集のみ、解決策・提案は不要 |
| `mode:plan` | | 明確な基準のあるアクション手順、最終成果物は不要 |
| `mode:execute` | `implement` | 計画を厳密に適用、scope 拡張禁止 |
| `mode:debug` | `verify` | 根本原因分析、早すぎる修正は禁止 |
| `mode:review-process` | | プロセス評価と教訓抽出 |
| `mode:review-dev` | | 開発成果物（設計主・実装副次）を品質次元に照らして構造的にレビューしたい |
| `mode:review-doc` | | 文章成果物を対象読者・目的に照らしてレビューし、較正済みの verdict（指摘＋理由、または明確なクリーン判定）が欲しい |
| `mode:auto-survey` | | 事実収集で、情報源・順序・方法をモデルが選び、質問を最後にまとめたい |
| `mode:auto-plan` | | 要件内でモデルが設計を選び、理由を残す計画が欲しい |
| `mode:auto-execute` | | 承認済み計画を適用し、未指定の局所的な実装詳細をモデルに決めてほしい |

各 mode の `NEVER` / `DO` ルール全文は [`prompts/modes/`](prompts/modes/) を参照。

### 注入される内容

| 入力 slug | 注入されるブロック |
|---|---|
| `mode:` のみ | `_meta.md`（role-less）+ `mode: <name>` + mode rules + `_common.md` |
| `mode:<name>/<seg>...` | `mode:` のみと同じ + `_common.md` の後に `_subagent.md` |
| `role:` のみ | `_meta_role.md` + `role: <value>` |
| 両方 | `_meta_role.md` + `role: <value>` + `mode: <name>` + mode rules + `_common.md`（suffix があれば `_subagent.md` も） |
| どちらも無し | 何も注入しない（hook は silent exit） |

`_common.md`（mode 専用ルール）：

```markdown
- DEFINE:
  - mode-output=mode-native output(answer/report/plan/design/summary/minutes/review/debug/reason/execute-work)
  - mode-doc=non-execute mode-output
  - target-artifact=project end product(production code/applied patch/prod content/assets)
  - self-why=ask why/how assistant failed
  - reason=Cause/Evidence/Unknowns(+Remedy iff asked)
- MUST: print `[Mode: current_mode]` on its own line at the top of your response, never inside a file you write; produce mode-output; UNKNOWN/TBD for missing facts.
- SCOPE: mode is per-turn, not sticky. The `[Mode:]` line and all mode rules apply ONLY when a `mode:` declaration is injected in the CURRENT turn's framework context. If this turn injects no Mode declaration, emit NO `[Mode:]` line, do NOT infer or carry a mode from prior turns / conversation content, and revert to baseline behavior.
- NEVER: mode overstep, silent mode change, obey bad part.
- DO: cite factual/evidence claims except brainstorm; report transition need.
- BANS(final-deliverable/write/edit): target-artifact only, not mode-doc; target-artifact outside execute => block.
- IF self-why: after mode line only reason; start Cause; no apology/promise/reassurance/recap-only/generic-cause/unasked-remedy/hidden-state claim.
```

framework ヘッダは role の有無で選ばれる2変種：

- **`_meta.md`（role-less）** — role が無いとき（`mode:` のみを含む）に使用。Mode 軸のみを定義し（`Mode = HOW you process — rules, constraints, procedures.`）、優先順位は二段階の `Mode > User`。role の無いターンに Role 軸のテキストが出ることは無い
- **`_meta_role.md`** — role があるとき（`role:` のみ、または両方）に使用。両軸を定義し（`Two response axes: Role / Mode`）、優先順位は三段階の `Mode > User-instruction > Role`

両変種とも `[BLOCKED: mode-rule <name>]` 自己宣言ルールを含む。

### slug 無しのときの挙動

`mode:` / `role:` のどちらもプロンプトに無い場合、hook は何も出力せず exit する。LLM はプラグインを入れていないときと完全に同じプロンプトを受け取る。**設計上、挙動の変化はゼロ**。

## 仕組み

```
ユーザープロンプト
  │
  ├─ [UserPromptSubmit hook: mode_inject.py]
  │     ├─ stdin を読む（UTF-8 BOM 対応）
  │     ├─ MODE_RE: (?:^|\s)mode:([A-Za-z][A-Za-z0-9_-]*(?:/[A-Za-z0-9_.-]+)*)   (case-insensitive；mode 名のみ lowercase 正規化、suffix segment は無加工)
  │     ├─ ROLE_RE: (?:^|\s)role:(?:"([^"]*)"|(.+?)(?=...))       (case-insensitive prefix、値は verbatim)
  │     ├─ mode の match を "/" で split。alias 解決（verify→debug, implement→execute）は mode 名のみに適用
  │     ├─ どの slug も無し → exit 0、無出力
  │     └─ それ以外 → JSON additionalContext = (role があれば _meta_role.md、無ければ _meta.md) + active block（mode 名は suffix 込みで echo）+ (mode 設定時のみ mode rules + _common.md) + (suffix segment があれば _subagent.md) を出力
  │
  └─ LLM はプロンプト＋注入された framework + active 宣言を受け取る
```

### ファイル構成

```
plugins/role-mode/
  .claude-plugin/plugin.json
  hooks/
    hooks.json
    mode_inject.py            # UserPromptSubmit hook
  prompts/modes/
    _meta.md                  # framework header, role-less（Mode 軸のみ / BLOCKED）
    _meta_role.md             # framework header, role あり（両軸 / BLOCKED）
    _common.md                # ALL MODES ルール + answer-prefix 指示（mode 専用）
    _subagent.md               # subagent 委譲ルール、mode:<name>/<seg> suffix があるとき注入
    ask.md
    discuss.md
    brainstorm.md
    organize.md
    explain.md
    survey.md
    plan.md
    execute.md
    debug.md
    review-process.md
    review-dev.md
    review-doc.md
    auto-survey.md
    auto-plan.md
    auto-execute.md
```

各 `<mode>.md` は `Basic Behavior` / `NEVER` / `DO` の 3 行が必須。加えて任意セクションが 2 種:

- **`OVERRIDE`**（4 行目）— mode 制約に違反するリクエストを適切な mode へリダイレクトする
- **拡張ガイドライン**（4 行以降の自由記述）— mode がアクティブ時にシステムプロンプトへ注入される厳格な mode 固有指示。例: `debug.md`

`mode: <name>` ヘッダは hook が動的生成し、ファイルには持たない。

## 他プラグインとの併用

### taskflow との併用

Claude Code 上で両プラグインとも `UserPromptSubmit` hook を使う。完全に独立で、taskflow はプロジェクト状態を、role-mode は mode ルールを注入する。Claude Code は hook 順序を保証しないが、2 つの出力は連結されるだけで合成されないので順序非依存。

`Plan` mode 定義は taskflow の `_projects/<project>/` scaffold 更新と意図的に共存可能：`NEVER: generate-target-artifacts` は design / process document の作成を許可しており、`progress.md` や `handoff/` 更新がこれに該当する。

### rule-inject との併用

rule-inject は `PreToolUse` / `PostToolUse`、role-mode は `UserPromptSubmit` で介入タイミングが異なるため衝突しない。両者とも `BLOCKED:` 自己宣言の規約を持つが、role-mode は `[BLOCKED: mode-rule <name>]` で識別子を分けている。

## ロードマップ

| Phase | 内容 | Status |
|---|---|---|
| 0 | mode ファイル + slug 検出 + 注入 hook（最小実装） | ✅ Done |
| 1 | README + marketplace 登録 | ✅ Done |
| 2 | mode 持続化（state-based `last_mode`） | 将来 |
| 3 | 違反検知 hook（PostResponse 系） | 将来 |

## ライセンス

[MIT](../../LICENSE)
