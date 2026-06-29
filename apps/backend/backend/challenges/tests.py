"""
Tests for the challenges app — Challenge and ChallengeHistory models.
Run with: pytest --ds=table_tennis_app.settings -v
"""
from django.test import TestCase
from django.utils import timezone
from datetime import timedelta

from users.models import User
from challenges.models import Challenge, ChallengeHistory
from ratings.models import Season


# ─────────────────────────────────────────────
# Helpers
# ─────────────────────────────────────────────

def make_user(username, email=None):
    return User.objects.create_user(
        username=username,
        email=email or f"{username}@example.com",
        password="Testpass123!",
    )


def make_season(name="Season 1"):
    now = timezone.now()
    return Season.objects.create(
        name=name,
        start_date=now,
        end_date=now + timedelta(days=14),
    )


def make_challenge(challenger, challenged, status="PENDING", is_forced=False,
                   hours_until_expiry=24):
    return Challenge.objects.create(
        challenger=challenger,
        challenged=challenged,
        status=status,
        is_forced=is_forced,
        expires_at=timezone.now() + timedelta(hours=hours_until_expiry),
    )


# ─────────────────────────────────────────────
# Challenge model tests
# ─────────────────────────────────────────────

class TestChallengeDefaults(TestCase):
    def setUp(self):
        self.challenger = make_user("challenger1")
        self.challenged = make_user("challenged1")

    def test_default_status_is_pending(self):
        c = make_challenge(self.challenger, self.challenged)
        self.assertEqual(c.status, "PENDING")

    def test_default_match_type_is_duel(self):
        c = make_challenge(self.challenger, self.challenged)
        self.assertEqual(c.match_type, "DUEL")

    def test_auto_sets_expires_at_if_not_provided(self):
        """Creating without explicit expires_at should trigger the save() fallback."""
        before = timezone.now()
        c = Challenge.objects.create(
            challenger=self.challenger,
            challenged=self.challenged,
        )
        self.assertGreater(c.expires_at, before)
        self.assertAlmostEqual(
            (c.expires_at - before).total_seconds(),
            86400,
            delta=30,  # allow 30-second tolerance
        )

    def test_str_contains_challenger_and_challenged_usernames(self):
        c = make_challenge(self.challenger, self.challenged)
        s = str(c)
        self.assertIn("challenger1", s)
        self.assertIn("challenged1", s)


class TestChallengeIsExpired(TestCase):
    def setUp(self):
        self.challenger = make_user("expirer")
        self.challenged = make_user("expiree")

    def test_is_not_expired_when_still_pending_and_in_future(self):
        c = make_challenge(self.challenger, self.challenged, hours_until_expiry=10)
        self.assertFalse(c.is_expired)

    def test_is_expired_when_pending_and_past_expiry(self):
        c = make_challenge(self.challenger, self.challenged, hours_until_expiry=-1)
        self.assertTrue(c.is_expired)

    def test_is_not_expired_when_already_accepted_even_if_past_time(self):
        c = make_challenge(self.challenger, self.challenged,
                           status="ACCEPTED", hours_until_expiry=-1)
        self.assertFalse(c.is_expired)


class TestChallengeTimeRemaining(TestCase):
    def setUp(self):
        self.challenger = make_user("timer1")
        self.challenged = make_user("timer2")

    def test_time_remaining_positive_for_pending_future_challenge(self):
        c = make_challenge(self.challenger, self.challenged, hours_until_expiry=10)
        self.assertGreater(c.time_remaining, 0)

    def test_time_remaining_zero_for_non_pending_challenge(self):
        c = make_challenge(self.challenger, self.challenged,
                           status="DECLINED", hours_until_expiry=10)
        self.assertEqual(c.time_remaining, 0)


class TestChallengeActions(TestCase):
    def setUp(self):
        self.challenger = make_user("actor1")
        self.challenged = make_user("actor2")

    def test_accept_sets_status_to_accepted(self):
        c = make_challenge(self.challenger, self.challenged)
        c.accept()
        self.assertEqual(c.status, "ACCEPTED")

    def test_accept_sets_responded_at(self):
        before = timezone.now()
        c = make_challenge(self.challenger, self.challenged)
        c.accept()
        self.assertGreaterEqual(c.responded_at, before)

    def test_decline_sets_status_to_declined(self):
        c = make_challenge(self.challenger, self.challenged)
        c.decline()
        self.assertEqual(c.status, "DECLINED")

    def test_cancel_sets_status_to_cancelled(self):
        c = make_challenge(self.challenger, self.challenged)
        c.cancel()
        self.assertEqual(c.status, "CANCELLED")

    def test_mark_expired_sets_status_expired_when_overdue(self):
        c = make_challenge(self.challenger, self.challenged, hours_until_expiry=-1)
        c.mark_expired()
        c.refresh_from_db()
        self.assertEqual(c.status, "EXPIRED")

    def test_mark_expired_does_not_change_status_when_not_overdue(self):
        c = make_challenge(self.challenger, self.challenged, hours_until_expiry=10)
        c.mark_expired()
        # Status should remain PENDING because the challenge has not expired yet
        self.assertEqual(c.status, "PENDING")


# ─────────────────────────────────────────────
# ChallengeHistory model tests
# ─────────────────────────────────────────────

class TestChallengeHistory(TestCase):
    def setUp(self):
        self.user = make_user("historyUser")
        self.season = make_season()

    def test_can_create_challenge_history(self):
        ch = ChallengeHistory.objects.create(user=self.user, season=self.season)
        self.assertEqual(ch.challenges_sent, 0)
        self.assertEqual(ch.challenges_won, 0)

    def test_str_contains_username_and_season_name(self):
        ch = ChallengeHistory.objects.create(user=self.user, season=self.season)
        s = str(ch)
        self.assertIn(self.user.username, s)
        self.assertIn(self.season.name, s)
