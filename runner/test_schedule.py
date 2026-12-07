"""The schedule grammar: what each form parses to, how often it fires, and when next.

    python3 -m unittest discover -s runner -p 'test_schedule.py'
"""
from __future__ import annotations

import sys
import unittest
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parent))

from schedule import Daily, Every, Weekly, cadence_seconds, next_fire, parse_schedule  # noqa: E402

TZ = ZoneInfo("America/New_York")
# A Wednesday.
WED = datetime(2026, 9, 16, 10, 0, tzinfo=TZ)


class ParseTest(unittest.TestCase):
    def test_each_form_parses(self) -> None:
        self.assertEqual(parse_schedule("daily 07:00"), Daily(7, 0))
        self.assertEqual(parse_schedule("daily 09:00 and on mount"), Daily(9, 0, True))
        self.assertEqual(parse_schedule("weekly sun 08:00"), Weekly(6, 8, 0))
        self.assertEqual(parse_schedule(" weekly mon 6:05 "), Weekly(0, 6, 5))
        self.assertEqual(parse_schedule("every 30m"), Every(1800))
        self.assertEqual(parse_schedule("every 2h"), Every(7200))

    def test_anything_else_is_refused_with_the_forms_it_wants(self) -> None:
        for text in ("weekly sunday 08:00", "weekly 08:00", "weekly sun", "daily 25:00",
                     "weekly sun 08:60", "every 0m", "monthly 1 08:00", ""):
            with self.subTest(text=text), self.assertRaises(ValueError) as caught:
                parse_schedule(text)
            if text.startswith(("monthly", "weekly sunday")):
                self.assertIn("weekly <mon..sun> HH:MM", str(caught.exception))


class CadenceTest(unittest.TestCase):
    def test_a_week_is_seven_days_so_quiet_means_two_missed_weeks(self) -> None:
        self.assertEqual(cadence_seconds(parse_schedule("weekly sun 08:00")), 7 * 86400)
        self.assertEqual(cadence_seconds(parse_schedule("daily 07:00")), 86400)
        self.assertEqual(cadence_seconds(parse_schedule("every 30m")), 1800)


class NextFireTest(unittest.TestCase):
    def test_weekly_fires_on_its_next_day_this_week_or_next(self) -> None:
        sun = parse_schedule("weekly sun 08:00")
        self.assertEqual(next_fire(sun, WED), datetime(2026, 9, 20, 8, 0, tzinfo=TZ))
        wed_early = parse_schedule("weekly wed 09:00")
        self.assertEqual(next_fire(wed_early, WED), datetime(2026, 9, 23, 9, 0, tzinfo=TZ))
        wed_late = parse_schedule("weekly wed 11:00")
        self.assertEqual(next_fire(wed_late, WED), datetime(2026, 9, 16, 11, 0, tzinfo=TZ))

    def test_the_exact_instant_is_not_its_own_next_fire(self) -> None:
        at = datetime(2026, 9, 20, 8, 0, tzinfo=TZ)
        self.assertEqual(next_fire(parse_schedule("weekly sun 08:00"), at), datetime(2026, 9, 27, 8, 0, tzinfo=TZ))
        self.assertEqual(next_fire(parse_schedule("daily 08:00"), at), datetime(2026, 9, 21, 8, 0, tzinfo=TZ))


if __name__ == "__main__":
    unittest.main()
