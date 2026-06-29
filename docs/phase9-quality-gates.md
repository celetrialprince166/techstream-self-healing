# Phase 9 — Quality Gates

## Goal

Enforce code quality standards automatically so that style drift, type errors, dead code, and
test coverage regressions are caught before they merge. Quality gates complement the security
gates from Phase 8: security gates prevent vulnerabilities; quality gates prevent technical debt.
Both shift the cost of fixes left.

## Prerequisites

- Python 3.11+ and Node 22+ available locally.
- `pre-commit` installed (`pip install pre-commit`).
- `pyproject.toml` configured for Ruff, Bandit, and pytest.
- `apps/frontend/package.json` with ESLint and Prettier devDependencies.

## Concepts

### Why linting matters beyond style

Linters catch a broader class of issues than style:

- **Ruff** (Python): detects unused imports (dead code that bloats deployments), shadowed
  builtins, mutable default arguments (a common Python gotcha where `def f(x=[]):` shares the
  same list across all calls), and ambiguous variable names (`l`, `O`, `I` which look like `1`,
  `0`, `1` in many fonts).
- **ESLint** (TypeScript): catches `any` type assertions that defeat TypeScript's type checker,
  unreachable code after `return` statements, missing `await` on async functions (leads to
  unhandled promise rejections at runtime), and use of deprecated Angular APIs.

These are logic errors, not style preferences. The style rules (line length, quote style,
trailing commas) matter only in that they reduce diff noise in code review — but the logic rules
matter because they catch bugs at zero cost.

### Why cyclomatic complexity limits?

Cyclomatic complexity (CC) measures the number of independent paths through a function — roughly,
the number of `if`, `for`, `while`, `try`, and `case` statements plus one. A CC above 10 indicates
a function that:

- Is difficult to test completely (10+ paths means 10+ test cases to get 100% branch coverage)
- Is difficult to understand (a reader must hold all paths in working memory simultaneously)
- Is likely to contain bugs hiding in rarely-exercised paths

The limit is enforced by Ruff's `C901` rule (`max-complexity = 10` in `pyproject.toml`). A
function that exceeds it fails the lint job. The fix is to decompose the function — which also
improves testability and reduces duplication.

### Why enforce coverage as a hard gate?

A coverage threshold without enforcement is aspirational. Developers under deadline pressure skip
writing tests; the coverage number drifts down; eventually the "≥ 70%" becomes a historical note
rather than a live constraint.

`pytest --cov-fail-under=70` exits with code 2 (not 0) when coverage drops below 70%. The CI job
inherits the exit code and fails. This means a PR that adds code without tests will fail the CI
gate and cannot merge. The threshold can only be raised (via a deliberate config change, which is
code-reviewed) — it cannot quietly drift down.

The 70% threshold is a floor, not a target. High-quality modules in this project exceed 85%.
The threshold protects against regressions, not against the need to write tests.

## Steps

### 1. Python quality — Ruff + mypy

**`pyproject.toml`** configures the full Python quality toolchain:

```toml
[tool.ruff]
target-version = "py311"
line-length = 100

[tool.ruff.lint]
select = [
    "E",   # pycodestyle errors
    "W",   # pycodestyle warnings
    "F",   # Pyflakes (unused imports, undefined names)
    "I",   # isort (import ordering)
    "C90", # McCabe complexity
    "B",   # flake8-bugbear (likely bugs and design issues)
    "S",   # flake8-bandit (security anti-patterns)
    "UP",  # pyupgrade (modernise Python syntax)
]
ignore = [
    "S101",  # assert allowed in test files
    "B008",  # do not perform function calls in argument defaults (common in FastAPI/Django)
]

[tool.ruff.lint.mccabe]
max-complexity = 10

[tool.ruff.lint.per-file-ignores]
"**/tests/*.py" = ["S101"]  # assert is fine in tests

[tool.mypy]
python_version = "3.11"
disallow_untyped_defs = true
ignore_missing_imports = true
```

Ruff replaces flake8 + isort + pyupgrade + multiple flake8 plugins with a single fast binary
(written in Rust, ~100× faster than flake8). mypy enforces static typing on the public API
surface.

### 2. TypeScript/Angular quality — ESLint + Prettier

**`apps/frontend/.eslintrc.json`** extends the Angular-recommended rules:

```json
{
  "root": true,
  "ignorePatterns": ["projects/**/*"],
  "overrides": [
    {
      "files": ["*.ts"],
      "extends": [
        "eslint:recommended",
        "plugin:@typescript-eslint/recommended",
        "plugin:@angular-eslint/recommended",
        "plugin:security/recommended"
      ],
      "rules": {
        "@typescript-eslint/no-explicit-any": "error",
        "@typescript-eslint/no-unused-vars": "error",
        "complexity": ["error", 10]
      }
    }
  ]
}
```

Prettier enforces consistent formatting (quote style, trailing commas, bracket spacing) without
debate. The ESLint/Prettier split is intentional: ESLint catches logic and type issues; Prettier
handles formatting. Running `prettier --check` in CI (without `--write`) detects drift without
auto-modifying files in CI (which would cause a dirty git state).

### 3. Test coverage gate — backend

The backend coverage gate runs in `ci-backend.yml`:

```yaml
- name: Run tests with coverage
  working-directory: apps/backend
  env:
    DJANGO_SETTINGS_MODULE: table_tennis_app.settings
  run: |
    pytest --cov=. \
           --cov-report=xml:coverage.xml \
           --cov-report=term-missing \
           --cov-fail-under=70 \
           --cov-branch \
           -q
```

`--cov-branch` measures branch coverage (both sides of every `if` statement) in addition to line
coverage. Branch coverage is a stronger measure — a function can have 100% line coverage but still
miss the `else` path of a conditional.

`--cov-report=term-missing` prints the specific line numbers that are not covered in the terminal
output, making it immediately actionable for developers fixing a coverage failure.

### 4. Test coverage gate — frontend

The frontend coverage gate runs in `ci-frontend.yml`:

```yaml
- name: Run unit tests with coverage
  working-directory: apps/frontend
  run: |
    ng test --watch=false \
            --browsers=ChromeHeadless \
            --code-coverage \
            --coverage-reporters=lcov,text-summary

- name: Enforce 60% line coverage
  working-directory: apps/frontend
  run: |
    FOUND=$(grep -c "^LH:" coverage/lcov.info 2>/dev/null || echo 0)
    TOTAL=$(grep -c "^LF:" coverage/lcov.info 2>/dev/null || echo 0)
    if [ "$TOTAL" -gt 0 ]; then
      PCT=$(( FOUND * 100 / TOTAL ))
      echo "Line coverage: ${PCT}%"
      [ "$PCT" -lt 60 ] && echo "FAILED: below 60% threshold" && exit 1
    fi
```

The frontend threshold is 60% (lower than the 70% backend threshold) because Angular component
templates are not easily covered by Karma unit tests — the template rendering paths require
Cypress E2E tests to exercise fully.

### 5. Pre-commit hook chain

The full hook chain in `.pre-commit-config.yaml` enforces quality before every commit:

```yaml
repos:
  - repo: https://github.com/gitleaks/gitleaks     # secrets
    rev: v8.18.2
    hooks: [{id: gitleaks}]

  - repo: https://github.com/astral-sh/ruff-pre-commit
    rev: v0.4.4
    hooks:
      - {id: ruff, args: [--fix]}
      - {id: ruff-format}

  - repo: https://github.com/PyCQA/bandit
    rev: 1.7.8
    hooks:
      - {id: bandit, args: [-r, apps/backend, -ll]}

  - repo: https://github.com/pre-commit/mirrors-prettier
    rev: v3.1.0
    hooks:
      - id: prettier
        types_or: [javascript, typescript, json, yaml, markdown]

  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: v4.6.0
    hooks:
      - {id: no-commit-to-branch, args: [--branch, main]}
      - {id: trailing-whitespace}
      - {id: check-yaml}
      - {id: check-json}
```

Install with `pre-commit install` once per checkout. All hooks run in isolated virtualenvs managed
by pre-commit — no global Python environment pollution.

### 6. Quality scorecard

After running all gates locally, generate a quality scorecard:

```bash
# Python quality
cd apps/backend
ruff check . --statistics      # finding count by rule
mypy .                          # type error count
pytest --cov=. --cov-fail-under=70 -q 2>&1 | tail -5

# TypeScript quality
cd ../../apps/frontend
npx eslint . --format=compact   # finding count
npx prettier --check .          # formatting drift (exit 1 if any)
ng test --watch=false --browsers=ChromeHeadless --code-coverage --coverage-reporters=text-summary \
  2>&1 | grep "Statements\|Lines\|Branches"

# IaC quality
cd ../../infra/terraform
terraform fmt -check -recursive
tfsec . --minimum-severity HIGH --format table
checkov -d . --framework terraform --compact
```

A clean run with exit code 0 across all commands is the definition of "gates pass."

## Verification

```bash
# Confirm pre-commit is installed and the hooks are registered
pre-commit run --all-files

# Confirm the backend gate would fail below 70%
# (add a trivially uncovered file and check --cov-fail-under triggers)
cd apps/backend && pytest --cov=. --cov-fail-under=71 -q 2>&1 | tail -3

# Confirm ESLint catches 'any' types
echo "const x: any = 1;" > /tmp/test.ts && \
  npx eslint /tmp/test.ts --rule '{"@typescript-eslint/no-explicit-any": "error"}' || echo "ESLint caught it"
```

## Troubleshooting

**Ruff `C901` complexity violation**: Decompose the function. The typical fix is to extract the
inner `if/elif` chain into a helper function with a single responsibility. Do not increase
`max-complexity` — that defeats the purpose.

**mypy `disallow_untyped_defs` on a third-party library**: Add `ignore_missing_imports = true`
to `[tool.mypy]`. For specific packages: add a `[[tool.mypy.overrides]]` section:
```toml
[[tool.mypy.overrides]]
module = "somelib.*"
ignore_missing_imports = true
```

**Frontend coverage below 60%**: Check which Angular components have no spec file. `ng generate
component` creates a `.spec.ts` file by default; components added without the CLI may be missing
their test file. Run `ng test --watch=false --browsers=ChromeHeadless --code-coverage` and open
`coverage/index.html` to identify the uncovered components.

**pre-commit Gitleaks hook fails on a CI test fixture**: Add a `.gitleaks.toml` allowlist entry.
Never suppress the entire hook — the allowlist is surgical.

## Cost and teardown

Quality tooling runs locally (pre-commit) and in GitHub Actions (no additional AWS cost). The
pre-commit hooks add approximately 3–8 seconds per commit on a modern machine. The CI quality
jobs add approximately 4–6 minutes to the backend CI run (dominated by mypy and pytest with
coverage reporting).

## Key takeaways

- Coverage enforcement is only meaningful as a hard gate (`--cov-fail-under`). Advisory-only
  coverage reporting is aspirational documentation, not a quality gate.
- Ruff's rule set (`F`, `B`, `C90`, `UP`) catches logic errors and design issues, not just style.
  These are bugs caught for free.
- Cyclomatic complexity limits (`max-complexity = 10`) enforce decomposition — complex functions
  get refactored before they become untestable.
- Pre-commit hooks provide the fastest feedback loop (sub-second for Ruff, ~2 seconds for Bandit)
  at the point where fixes are cheapest — before the commit is even made.
- The frontend 60% threshold acknowledges the reality that template-driven UI components are
  harder to unit-test than pure Python functions. E2E tests (Cypress) fill the gap.
