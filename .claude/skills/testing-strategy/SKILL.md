---
name: testing-strategy
description: Enforces the TechStream test pyramid — Django/pytest unit and integration tests with a ≥70% coverage gate, Angular Karma unit tests, Cypress E2E for golden paths, k6 load tests for the chaos baseline, and Lambda/SSM remediation unit tests for Phase 4. Writes missing tests, configures pytest/karma/cypress/k6, enforces coverage thresholds as hard CI gates, and produces a test inventory. Use when writing tests, configuring test runners, setting coverage thresholds, or when a phase requires test evidence.
---

# Testing strategy

Tests are the contract between intent and implementation. Every layer of the stack
has tests; the chaos and self-healing phases have specific tests that prove the
recovery machinery works in isolation before the integration proof.

## The test pyramid

```
        [E2E — Cypress]          Few, slow, highest confidence
       [Integration — pytest]    Some, moderate speed, DB + services
      [Unit — pytest / Karma]    Many, fast, fully isolated
    [Contract — DRF test client] API surface, auth gates, response shapes
  [Load baseline — k6]           Establishes normal error-rate < 5%
```

## Backend (Django + pytest)

### Setup (`pyproject.toml`)
```toml
[tool.pytest.ini_options]
DJANGO_SETTINGS_MODULE = "table_tennis_app.settings"
addopts = "--cov=. --cov-fail-under=70 --cov-report=xml --cov-branch -v"
testpaths = ["."]
python_files = "test_*.py *_test.py"
python_classes = "Test*"
python_functions = "test_*"

[tool.coverage.run]
omit = ["*/migrations/*", "manage.py", "*/asgi.py", "*/wsgi.py"]
branch = true

[tool.coverage.report]
fail_under = 70
```

### Unit test pattern (per Django app)
```python
# apps/backend/backend/ratings/tests/test_elo.py
import pytest
from ratings.elo import calculate_elo_change

def test_elo_winner_gains_points():
    delta = calculate_elo_change(winner_rating=1000, loser_rating=1000)
    assert delta > 0

def test_elo_heavy_favorite_gains_less():
    delta_favorite = calculate_elo_change(winner_rating=1500, loser_rating=1000)
    delta_underdog = calculate_elo_change(winner_rating=1000, loser_rating=1500)
    assert delta_favorite < delta_underdog
```

### Integration test pattern (real DB)
```python
# apps/backend/backend/matches/tests/integration/test_match_creation.py
import pytest
from django.test import TestCase
from matches.models import Match

@pytest.mark.django_db
def test_match_creates_rating_update():
    # Arrange: use fixtures or factory_boy
    # Act: POST to /api/matches/
    # Assert: check DB state, response status
    pass
```

### Contract test pattern (API surface)
```python
# apps/backend/backend/users/tests/test_api.py
import pytest
from rest_framework.test import APIClient

@pytest.mark.django_db
class TestUserAPI:
    def test_unauthenticated_returns_401(self):
        client = APIClient()
        response = client.get('/api/users/')
        assert response.status_code == 401

    def test_authenticated_returns_200(self, authenticated_client):
        response = authenticated_client.get('/api/users/')
        assert response.status_code == 200
        assert 'results' in response.data
```

## Frontend (Angular + Karma + Cypress)

### Karma coverage threshold (`karma.conf.js`)
```js
coverageReporter: {
  check: {
    global: {
      statements: 60,
      branches: 50,
      functions: 60,
      lines: 60
    }
  }
}
```

### Component unit test pattern
```typescript
// src/app/matches/match-list.component.spec.ts
describe('MatchListComponent', () => {
  it('should display matches from the API', () => {
    // use TestBed + HttpClientTestingModule
  });
});
```

### Cypress E2E (golden paths only)
```typescript
// cypress/e2e/auth.cy.ts
describe('Authentication', () => {
  it('should log in with valid credentials', () => {
    cy.visit('/login');
    cy.get('[data-cy=email]').type('admin@example.com');
    cy.get('[data-cy=password]').type('password{enter}');
    cy.url().should('include', '/dashboard');
  });
});
```

## Load baseline (k6)

The load test establishes the normal baseline (< 5% error rate at 50 RPS).
The chaos script must push the error rate above 5%; self-healing must bring it back.

```javascript
// chaos/load-test.js
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Rate } from 'k6/metrics';

const errorRate = new Rate('errors');

export const options = {
  stages: [
    { duration: '1m', target: 50 },   // ramp to 50 VU
    { duration: '3m', target: 50 },   // steady state
    { duration: '30s', target: 0 },   // ramp down
  ],
  thresholds: {
    errors: ['rate<0.05'],            // < 5% error rate
    http_req_duration: ['p(95)<500'], // 95th percentile < 500ms
  },
};

export default function () {
  const res = http.get(`${__ENV.ALB_URL}/api/health/`);
  errorRate.add(res.status >= 500);
  check(res, { 'status is 2xx': (r) => r.status < 400 });
  sleep(1);
}
```

## Remediation unit tests (Phase 4 anchor)

```python
# infra/terraform/modules/lambda/tests/test_handler.py
import json
import pytest
from unittest.mock import patch, MagicMock
from handler import lambda_handler

ALERTMANAGER_PAYLOAD = {
    "version": "4",
    "alerts": [{
        "status": "firing",
        "labels": {"alertname": "HighErrorRate"},
        "annotations": {"description": "Error rate > 5%"}
    }]
}

@patch('handler.boto3.client')
def test_handler_sends_ssm_command(mock_boto3):
    mock_ssm = MagicMock()
    mock_boto3.return_value = mock_ssm
    lambda_handler({"body": json.dumps(ALERTMANAGER_PAYLOAD)}, {})
    mock_ssm.send_command.assert_called_once()

@patch('handler.boto3.client')
def test_handler_is_idempotent(mock_boto3):
    # Calling twice should not raise
    mock_ssm = MagicMock()
    mock_boto3.return_value = mock_ssm
    lambda_handler({"body": json.dumps(ALERTMANAGER_PAYLOAD)}, {})
    lambda_handler({"body": json.dumps(ALERTMANAGER_PAYLOAD)}, {})
    assert mock_ssm.send_command.call_count == 2
```

## Done when
- Backend pytest runs clean with ≥70% coverage.
- Frontend Karma runs with no failures.
- Cypress E2E golden paths pass.
- k6 baseline script exists and runs against the deployed ALB.
- Lambda handler has unit tests covering the happy path and idempotency.
