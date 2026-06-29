"""
Tests for the matches app — Match, Game, and MatchEvent models.
Run with: pytest --ds=table_tennis_app.settings -v
"""
import pytest
from django.test import TestCase
from django.utils import timezone
from datetime import timedelta

from users.models import User
from matches.models import Match, Game, MatchEvent


# ─────────────────────────────────────────────
# Fixtures / helpers
# ─────────────────────────────────────────────

def make_user(username, email=None):
    return User.objects.create_user(
        username=username,
        email=email or f"{username}@example.com",
        password="Testpass123!",
    )


def make_match(player1, player2, status="SCHEDULED", match_format="BEST_OF_3"):
    return Match.objects.create(
        player1=player1,
        player2=player2,
        status=status,
        match_format=match_format,
    )


# ─────────────────────────────────────────────
# Match model tests
# ─────────────────────────────────────────────

class TestMatchDefaults(TestCase):
    def setUp(self):
        self.p1 = make_user("alice")
        self.p2 = make_user("bob")

    def test_default_status_is_scheduled(self):
        match = make_match(self.p1, self.p2)
        self.assertEqual(match.status, "SCHEDULED")

    def test_default_match_format_is_best_of_3(self):
        match = make_match(self.p1, self.p2)
        self.assertEqual(match.match_format, "BEST_OF_3")

    def test_default_is_rated_true(self):
        match = make_match(self.p1, self.p2)
        self.assertTrue(match.is_rated)

    def test_default_games_won_are_zero(self):
        match = make_match(self.p1, self.p2)
        self.assertEqual(match.player1_games_won, 0)
        self.assertEqual(match.player2_games_won, 0)

    def test_str_contains_player_usernames(self):
        match = make_match(self.p1, self.p2)
        s = str(match)
        self.assertIn("alice", s)
        self.assertIn("bob", s)


class TestMatchStartAndComplete(TestCase):
    def setUp(self):
        self.p1 = make_user("charlie")
        self.p2 = make_user("diana")
        self.match = make_match(self.p1, self.p2)

    def test_start_match_sets_status_in_progress(self):
        self.match.start_match()
        self.assertEqual(self.match.status, "IN_PROGRESS")

    def test_start_match_sets_started_at(self):
        before = timezone.now()
        self.match.start_match()
        self.assertGreaterEqual(self.match.started_at, before)

    def test_complete_match_sets_status_completed(self):
        self.match.start_match()
        self.match.complete_match(winner=self.p1)
        self.assertEqual(self.match.status, "COMPLETED")

    def test_complete_match_records_winner(self):
        self.match.start_match()
        self.match.complete_match(winner=self.p1)
        self.assertEqual(self.match.winner, self.p1)

    def test_complete_match_sets_completed_at(self):
        self.match.start_match()
        before = timezone.now()
        self.match.complete_match(winner=self.p2)
        self.assertGreaterEqual(self.match.completed_at, before)


class TestMatchDurationProperties(TestCase):
    def setUp(self):
        self.p1 = make_user("eve")
        self.p2 = make_user("frank")
        self.match = make_match(self.p1, self.p2)

    def test_duration_minutes_returns_none_when_not_started(self):
        self.assertIsNone(self.match.duration_minutes)

    def test_duration_minutes_returns_none_when_only_started(self):
        self.match.started_at = timezone.now()
        self.assertIsNone(self.match.duration_minutes)

    def test_duration_minutes_calculates_correctly(self):
        now = timezone.now()
        self.match.started_at = now - timedelta(minutes=30)
        self.match.completed_at = now
        self.match.save()
        self.assertAlmostEqual(self.match.duration_minutes, 30, delta=0.1)

    def test_is_marathon_false_for_short_match(self):
        now = timezone.now()
        self.match.started_at = now - timedelta(minutes=45)
        self.match.completed_at = now
        self.match.save()
        self.assertFalse(self.match.is_marathon)

    def test_is_marathon_true_for_long_match(self):
        now = timezone.now()
        self.match.started_at = now - timedelta(minutes=90)
        self.match.completed_at = now
        self.match.save()
        self.assertTrue(self.match.is_marathon)

    def test_is_marathon_false_when_no_duration(self):
        self.assertFalse(self.match.is_marathon)


# ─────────────────────────────────────────────
# Game model tests
# ─────────────────────────────────────────────

class TestGameProperties(TestCase):
    def setUp(self):
        self.p1 = make_user("grace")
        self.p2 = make_user("heidi")
        self.match = make_match(self.p1, self.p2, status="IN_PROGRESS")
        self.game = Game.objects.create(match=self.match, game_number=1)

    def test_str_contains_game_number(self):
        s = str(self.game)
        self.assertIn("1", s)

    def test_is_deuce_false_when_scores_below_ten(self):
        self.game.player1_score = 9
        self.game.player2_score = 9
        self.assertFalse(self.game.is_deuce)

    def test_is_deuce_true_when_both_at_ten(self):
        self.game.player1_score = 10
        self.game.player2_score = 10
        self.assertTrue(self.game.is_deuce)

    def test_is_deuce_true_when_both_above_ten(self):
        self.game.player1_score = 12
        self.game.player2_score = 11
        self.assertTrue(self.game.is_deuce)

    def test_score_difference_returns_absolute_value(self):
        self.game.player1_score = 8
        self.game.player2_score = 3
        self.assertEqual(self.game.score_difference, 5)

    def test_score_difference_when_equal(self):
        self.game.player1_score = 5
        self.game.player2_score = 5
        self.assertEqual(self.game.score_difference, 0)


class TestGameAddPoint(TestCase):
    def setUp(self):
        self.p1 = make_user("ivan")
        self.p2 = make_user("judy")
        self.match = make_match(self.p1, self.p2, status="IN_PROGRESS")
        self.game = Game.objects.create(match=self.match, game_number=1)

    def test_add_point_increments_player1_score(self):
        self.game.add_point(self.p1)
        self.game.refresh_from_db()
        self.assertEqual(self.game.player1_score, 1)

    def test_add_point_increments_player2_score(self):
        self.game.add_point(self.p2)
        self.game.refresh_from_db()
        self.assertEqual(self.game.player2_score, 1)

    def test_game_completes_when_player1_wins_to_11(self):
        # Drive player1 to 11 with a 2-point lead
        self.game.player1_score = 10
        self.game.player2_score = 5
        self.game.save()
        self.game.add_point(self.p1)
        self.game.refresh_from_db()
        self.assertTrue(self.game.is_completed)
        self.assertEqual(self.game.winner, self.p1)

    def test_game_does_not_complete_without_two_point_lead_at_deuce(self):
        # Both at 10 — reaching 11 alone is not enough to win
        self.game.player1_score = 10
        self.game.player2_score = 10
        self.game.save()
        self.game.add_point(self.p1)
        self.game.refresh_from_db()
        self.assertFalse(self.game.is_completed)

    def test_game_completes_after_deuce_with_two_point_lead(self):
        self.game.player1_score = 11
        self.game.player2_score = 10
        self.game.save()
        self.game.add_point(self.p1)
        self.game.refresh_from_db()
        self.assertTrue(self.game.is_completed)
        self.assertEqual(self.game.winner, self.p1)


# ─────────────────────────────────────────────
# MatchEvent model tests
# ─────────────────────────────────────────────

class TestMatchEvent(TestCase):
    def setUp(self):
        self.p1 = make_user("karl")
        self.p2 = make_user("lena")
        self.match = make_match(self.p1, self.p2, status="IN_PROGRESS")
        self.game = Game.objects.create(match=self.match, game_number=1)

    def test_can_create_point_event(self):
        event = MatchEvent.objects.create(
            match=self.match,
            game=self.game,
            event_type="POINT",
            player=self.p1,
            player1_score=1,
            player2_score=0,
        )
        self.assertEqual(event.event_type, "POINT")

    def test_str_contains_event_type_display(self):
        event = MatchEvent.objects.create(
            match=self.match,
            game=self.game,
            event_type="TIMEOUT",
            player=self.p1,
        )
        self.assertIn("Timeout", str(event))
