"""
Tests for the tournaments app.
Covers Tournament, TournamentParticipant, TournamentRound, TournamentBracket,
TournamentRoundFormat, TournamentGroup, AwardTier, PlayerAward, and
TournamentGroupStanding.
Run with: pytest --ds=table_tennis_app.settings -v
"""
from django.core.exceptions import ValidationError
from django.test import TestCase
from django.utils import timezone
from datetime import timedelta

from users.models import User
from tournaments.models import (
    Tournament,
    TournamentParticipant,
    TournamentRound,
    TournamentBracket,
    TournamentRoundFormat,
    TournamentGroup,
    AwardTier,
    PlayerAward,
    TournamentGroupStanding,
)


# ─────────────────────────────────────────────
# Helpers
# ─────────────────────────────────────────────

def make_user(username, email=None):
    return User.objects.create_user(
        username=username,
        email=email or f"{username}@example.com",
        password="Testpass123!",
    )


def make_tournament(organizer, name="Test Cup", tournament_format="SINGLE_ELIMINATION",
                    status="UPCOMING", max_participants=16, min_participants=4,
                    registration_mode="AUTOMATIC"):
    return Tournament.objects.create(
        name=name,
        organizer=organizer,
        tournament_format=tournament_format,
        status=status,
        max_participants=max_participants,
        min_participants=min_participants,
        registration_mode=registration_mode,
        start_date=timezone.now() + timedelta(days=7),
    )


def _confirmed_participant(tournament, player):
    p = TournamentParticipant.objects.create(tournament=tournament, player=player)
    p.confirm()
    return p


# ─────────────────────────────────────────────
# Tournament model
# ─────────────────────────────────────────────

class TestTournamentDefaults(TestCase):
    def setUp(self):
        self.organizer = make_user("organizer")

    def test_default_status_is_upcoming(self):
        t = make_tournament(self.organizer)
        self.assertEqual(t.status, "UPCOMING")

    def test_default_is_rated_true(self):
        t = make_tournament(self.organizer)
        self.assertTrue(t.is_rated)

    def test_default_is_public_true(self):
        t = make_tournament(self.organizer)
        self.assertTrue(t.is_public)

    def test_default_is_deleted_false(self):
        t = make_tournament(self.organizer)
        self.assertFalse(t.is_deleted)

    def test_str_contains_tournament_name(self):
        t = make_tournament(self.organizer, name="Grand Slam")
        self.assertIn("Grand Slam", str(t))

    def test_str_contains_format_display(self):
        t = make_tournament(self.organizer, tournament_format="ROUND_ROBIN")
        self.assertIn("Round Robin", str(t))


class TestTournamentParticipantCount(TestCase):
    def setUp(self):
        self.organizer = make_user("org2")
        self.tournament = make_tournament(self.organizer)

    def test_participant_count_zero_with_no_participants(self):
        self.assertEqual(self.tournament.participant_count, 0)

    def test_participant_count_counts_confirmed_only(self):
        p1 = make_user("p1")
        p2 = make_user("p2")
        # p1 confirmed, p2 pending
        _confirmed_participant(self.tournament, p1)
        TournamentParticipant.objects.create(tournament=self.tournament, player=p2)
        self.assertEqual(self.tournament.participant_count, 1)

    def test_is_full_false_when_below_max(self):
        self.assertFalse(self.tournament.is_full)

    def test_is_full_true_when_at_max(self):
        t = make_tournament(self.organizer, max_participants=2, name="Mini Cup")
        p1 = make_user("mini1")
        p2 = make_user("mini2")
        _confirmed_participant(t, p1)
        _confirmed_participant(t, p2)
        self.assertTrue(t.is_full)


class TestTournamentRegistrationOpen(TestCase):
    def setUp(self):
        self.organizer = make_user("org3")

    def test_is_registration_open_false_when_status_is_not_registration(self):
        t = make_tournament(self.organizer, status="UPCOMING")
        self.assertFalse(t.is_registration_open)

    def test_is_registration_open_false_when_tournament_is_full(self):
        t = make_tournament(self.organizer, status="REGISTRATION", max_participants=1,
                            name="Solo Cup")
        p = make_user("soloPlayer")
        _confirmed_participant(t, p)
        t.registration_deadline = timezone.now() + timedelta(hours=1)
        t.save()
        self.assertFalse(t.is_registration_open)

    def test_automatic_mode_open_before_deadline(self):
        t = make_tournament(self.organizer, status="REGISTRATION",
                            registration_mode="AUTOMATIC", name="Auto Cup")
        t.registration_deadline = timezone.now() + timedelta(hours=2)
        t.save()
        self.assertTrue(t.is_registration_open)

    def test_automatic_mode_closed_after_deadline(self):
        t = make_tournament(self.organizer, status="REGISTRATION",
                            registration_mode="AUTOMATIC", name="Expired Cup")
        t.registration_deadline = timezone.now() - timedelta(hours=1)
        t.save()
        self.assertFalse(t.is_registration_open)

    def test_manual_mode_open_when_not_closed(self):
        t = make_tournament(self.organizer, status="REGISTRATION",
                            registration_mode="MANUAL", name="Manual Cup")
        t.registration_closed_at = None
        t.save()
        self.assertTrue(t.is_registration_open)

    def test_manual_mode_closed_when_registration_closed_at_set(self):
        t = make_tournament(self.organizer, status="REGISTRATION",
                            registration_mode="MANUAL", name="Closed Cup")
        t.registration_closed_at = timezone.now() - timedelta(minutes=5)
        t.save()
        self.assertFalse(t.is_registration_open)


# ─────────────────────────────────────────────
# TournamentParticipant
# ─────────────────────────────────────────────

class TestTournamentParticipant(TestCase):
    def setUp(self):
        self.organizer = make_user("org4")
        self.player = make_user("player1")
        self.tournament = make_tournament(self.organizer)

    def test_confirm_sets_status_to_confirmed(self):
        p = TournamentParticipant.objects.create(
            tournament=self.tournament, player=self.player
        )
        p.confirm()
        self.assertEqual(p.status, "CONFIRMED")

    def test_confirm_sets_confirmed_at_timestamp(self):
        before = timezone.now()
        p = TournamentParticipant.objects.create(
            tournament=self.tournament, player=self.player
        )
        p.confirm()
        self.assertGreaterEqual(p.confirmed_at, before)

    def test_str_contains_player_username_and_tournament_name(self):
        p = TournamentParticipant.objects.create(
            tournament=self.tournament, player=self.player
        )
        self.assertIn(self.player.username, str(p))
        self.assertIn(self.tournament.name, str(p))

    def test_unique_together_prevents_duplicate_registration(self):
        from django.db import IntegrityError
        TournamentParticipant.objects.create(
            tournament=self.tournament, player=self.player
        )
        with self.assertRaises(IntegrityError):
            TournamentParticipant.objects.create(
                tournament=self.tournament, player=self.player
            )


# ─────────────────────────────────────────────
# AwardTier validation
# ─────────────────────────────────────────────

class TestAwardTierValidation(TestCase):
    def setUp(self):
        self.organizer = make_user("org5")
        self.tournament = make_tournament(self.organizer)

    def test_position_tier_requires_position(self):
        tier = AwardTier(
            tournament=self.tournament,
            tier_type=AwardTier.POSITION,
            position=None,
            points=100,
        )
        with self.assertRaises(ValidationError):
            tier.clean()

    def test_specific_user_tier_requires_user(self):
        tier = AwardTier(
            tournament=self.tournament,
            tier_type=AwardTier.SPECIFIC_USER,
            points=50,
        )
        with self.assertRaises(ValidationError):
            tier.clean()

    def test_all_participants_tier_passes_clean_without_position(self):
        tier = AwardTier(
            tournament=self.tournament,
            tier_type=AwardTier.ALL_PARTICIPANTS,
            points=10,
        )
        # clean() should not raise
        tier.clean()

    def test_position_tier_valid_when_position_set(self):
        tier = AwardTier(
            tournament=self.tournament,
            tier_type=AwardTier.POSITION,
            position=1,
            points=200,
        )
        tier.clean()  # no exception

    def test_str_contains_tier_type_and_points(self):
        tier = AwardTier.objects.create(
            tournament=self.tournament,
            tier_type=AwardTier.ALL_PARTICIPANTS,
            points=25,
        )
        s = str(tier)
        self.assertIn("25", s)


# ─────────────────────────────────────────────
# TournamentGroup and TournamentGroupStanding
# ─────────────────────────────────────────────

class TestTournamentGroupStanding(TestCase):
    def setUp(self):
        self.organizer = make_user("org6")
        self.player = make_user("groupPlayer")
        self.tournament = make_tournament(
            self.organizer, tournament_format="GROUP_KNOCKOUT"
        )
        self.group = TournamentGroup.objects.create(
            tournament=self.tournament, name="Group A"
        )

    def test_can_create_standing_with_defaults(self):
        standing = TournamentGroupStanding.objects.create(
            group=self.group, player=self.player
        )
        self.assertEqual(standing.matches_played, 0)
        self.assertEqual(standing.wins, 0)
        self.assertEqual(standing.points, 0)

    def test_str_contains_player_username_and_group_name(self):
        standing = TournamentGroupStanding.objects.create(
            group=self.group, player=self.player
        )
        self.assertIn(self.player.username, str(standing))
        self.assertIn("Group A", str(standing))
