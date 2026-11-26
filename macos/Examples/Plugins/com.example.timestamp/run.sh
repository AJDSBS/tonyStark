#!/bin/sh
cat > /dev/null
now=$(date '+%Y-%m-%d %H:%M:%S')
echo "{\"ok\":true,\"message\":\"Copied the time\",\"effects\":[{\"type\":\"clipboard\",\"text\":\"$now\"},{\"type\":\"notify\",\"text\":\"Copied $now\"}]}"
