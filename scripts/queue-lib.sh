#!/usr/bin/env bash
# Shared queue helpers, sourced by repo-queue.sh and queue-pump.sh.
# Sourcing must stay side-effect free (function definitions only): both
# writers derive payload paths from queue_slug, so the rule lives once.

# Payload file prefix: queue/<repo_slug>__<ticket> where repo_slug replaces
# every "/" with "__" so two repos sharing a ticket name never collide.
queue_slug() { # <repo> -> slug with / replaced by __
  printf '%s' "$1" | sed 's|/|__|g'
}
