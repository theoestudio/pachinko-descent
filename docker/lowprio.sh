#!/bin/sh
# lowprio inside a Switchyard place's container: the container is already
# capped and at low priority, so run the command as is. The Makefile wraps
# its heavy targets in lowprio, and an agent may run `lowprio make test`,
# which reaches here as a nested lowprio.
exec "$@"
