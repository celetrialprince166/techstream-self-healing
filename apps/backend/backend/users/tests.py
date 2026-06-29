"""
Tests for the users app — User, PlayerProfile, Achievement, and SuperAdmin models.
Run with: pytest --ds=table_tennis_app.settings -v
"""
from django.test import TestCase
from django.db import IntegrityError

from users.models import User, PlayerProfile, Achievement, SuperAdmin


# ─────────────────────────────────────────────
# Helpers
# ─────────────────────────────────────────────

def make_user(username, email=None, role="PLAYER"):
    return User.objects.create_user(
        username=username,
        email=email or f"{username}@example.com",
        password="Testpass123!",
        role=role,
    )


# ─────────────────────────────────────────────
# User model tests
# ─────────────────────────────────────────────

class TestUserModel(TestCase):
    def test_default_role_is_player(self):
        user = make_user("testplayer")
        self.assertEqual(user.role, "PLAYER")

    def test_can_create_admin_role(self):
        user = make_user("adminuser", role="ADMIN")
        self.assertEqual(user.role, "ADMIN")

    def test_can_create_referee_role(self):
        user = make_user("refuser", role="REFEREE")
        self.assertEqual(user.role, "REFEREE")

    def test_str_contains_username_and_role(self):
        user = make_user("struser")
        s = str(user)
        self.assertIn("struser", s)
        self.assertIn("PLAYER", s)

    def test_email_must_be_unique(self):
        make_user("user_a", email="shared@example.com")
        with self.assertRaises(IntegrityError):
            User.objects.create_user(
                username="user_b",
                email="shared@example.com",
                password="Testpass123!",
            )


# ─────────────────────────────────────────────
# PlayerProfile tests
# ─────────────────────────────────────────────

class TestPlayerProfile(TestCase):
    def setUp(self):
        self.user = make_user("profileUser")
        self.profile = PlayerProfile.objects.create(user=self.user)

    def test_default_rating_is_1000(self):
        self.assertEqual(self.profile.current_rating, 1000)

    def test_default_league_is_amateur(self):
        self.assertEqual(self.profile.league, "AMATEUR")

    def test_win_rate_zero_with_no_matches(self):
        self.assertEqual(self.profile.win_rate, 0.0)

    def test_loss_rate_zero_with_no_matches(self):
        self.assertEqual(self.profile.loss_rate, 0.0)

    def test_win_rate_calculated_correctly(self):
        self.profile.total_matches = 10
        self.profile.wins = 7
        self.assertEqual(self.profile.win_rate, 70.0)

    def test_loss_rate_calculated_correctly(self):
        self.profile.total_matches = 10
        self.profile.losses = 3
        self.assertEqual(self.profile.loss_rate, 30.0)

    def test_update_league_promotes_to_pro_at_1500(self):
        self.profile.current_rating = 1500
        self.profile.update_league()
        self.assertEqual(self.profile.league, "PRO")

    def test_update_league_demotes_to_amateur_below_1500(self):
        self.profile.league = "PRO"
        self.profile.current_rating = 1499
        self.profile.save()
        self.profile.update_league()
        self.assertEqual(self.profile.league, "AMATEUR")

    def test_update_league_no_change_when_already_correct(self):
        # Rating 1200 + AMATEUR — no save should be triggered
        self.profile.current_rating = 1200
        self.profile.league = "AMATEUR"
        self.profile.save()
        self.profile.update_league()
        self.assertEqual(self.profile.league, "AMATEUR")

    def test_str_contains_username(self):
        self.assertIn(self.user.username, str(self.profile))


# ─────────────────────────────────────────────
# Achievement tests
# ─────────────────────────────────────────────

class TestAchievement(TestCase):
    def setUp(self):
        self.user = make_user("achiever")

    def test_can_create_achievement(self):
        ach = Achievement.objects.create(
            user=self.user,
            achievement_type="MARATHON",
            description="Played a marathon match",
        )
        self.assertEqual(ach.achievement_type, "MARATHON")

    def test_str_contains_username_and_display_name(self):
        ach = Achievement.objects.create(
            user=self.user,
            achievement_type="GIANT_SLAYER",
            description="Beat a higher-rated player",
        )
        s = str(ach)
        self.assertIn("achiever", s)
        self.assertIn("Giant Slayer", s)


# ─────────────────────────────────────────────
# SuperAdmin tests
# ─────────────────────────────────────────────

class TestSuperAdmin(TestCase):
    def setUp(self):
        self.user = make_user("superadmin", role="ADMIN")

    def test_can_create_super_admin_profile(self):
        sa = SuperAdmin.objects.create(user=self.user, admin_level="SUPER")
        self.assertEqual(sa.admin_level, "SUPER")

    def test_str_contains_username(self):
        sa = SuperAdmin.objects.create(user=self.user)
        self.assertIn(self.user.username, str(sa))
