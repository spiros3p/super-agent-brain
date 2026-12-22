# Queue pump cron (U13)

Answer first: when check `U13` is enabled in `CHECKS.md`, install the cron entry below on the host running the workspace (replace `/path/to/super-agent-brain` with your workspace root path).

```cron
0 */2 * * * /path/to/super-agent-brain/scripts/queue-pump.sh >> /var/log/super-agent-brain-queue-pump.log 2>&1
```

Check:

```sh
ls -l /path/to/super-agent-brain/scripts/queue-pump.sh
tail -50 /var/log/super-agent-brain-queue-pump.log
```
