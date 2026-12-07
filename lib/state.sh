#!/usr/bin/env bash
# state.sh — container state as JSON files, mutated only inside an flock critical section.
# OS concept: synchronization (mutual exclusion with an advisory file lock).
# Implemented in Phase 1: state_lock, state_unlock, state_write, state_get,
#                         state_set_field, state_list, event_append.
