#!/bin/bash
# Routine: doorbook-year-review.
#
# Once a year, after the December cycle's review is written, reviews the year: the cycle
# reports, the rules ledger, the hypotheses and the full log, through the same read-only
# session as the cycle review (the doorbook project's scripts/review/cycle_review.py --year).
# It writes $HELM_STATE/doorbook/reports/years/<year>.md and pushes once. Every other run is a
# skip without a Claude call. The cycle review's script does the work under this name.

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
exec env DOORBOOK_REVIEW_ROUTINE=doorbook-year-review "$ENGINE/runner/routines/doorbook-cycle-review.sh"
