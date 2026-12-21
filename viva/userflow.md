# MiniBox: User Flow

What a user does, from installation to clean-up, and what happens underneath.

```
 install --> import image --> run container --> watch / work in it --> stop --> remove
                                   ^                    |
                                   |                    v
                                   +---- new image <-- commit
```

## 1. Set up (once)

```bash
sudo scripts/install.sh
scripts/fetch-alpine.sh
sudo minibox image import alpine images/alpine-minirootfs-*.tar.gz
sudo minibox images
```

## 2. Run a container

**Interactive:** you get a shell inside. `exit` ends the container.

```bash
sudo minibox run --cpu 0.5 --mem 128M --pids 50 alpine sh
```

**In the background:** prints the ID and returns. The next steps use `$id`.

```bash
id=$(sudo minibox run -d --cpu 0.5 --mem 64M --pids 20 alpine sh /demo/cpu_hog.sh 2)
```

| You do | MiniBox does |
|---|---|
| Press Enter | Checks the limits and the image, reserves an ID under the lock |
| | Mounts the overlay, creates the cgroup, writes the limits |
| | Starts the program as PID 1 in new namespaces, with privileges removed |
| See the prompt or the ID | Records `running` and the host PID |

If a limit or image name is wrong, you get an error message and nothing is created.

## 3. Look at it

```bash
sudo minibox ps                # live CPU, memory and process counts
sudo minibox explain $id       # plain-English description with proof
sudo minibox logs $id
sudo minibox-dash              # terminal dashboard
sudo minibox-ui                # web control panel
```

## 4. Work in it

```bash
sudo minibox exec $id sh       # a shell inside; type exit to leave
sudo minibox pause $id         # CPU drops to 0, memory is kept
sudo minibox resume $id        # continues where it was
```

## 5. When a limit is reached

| The program | The kernel | The user sees |
|---|---|---|
| Uses too much CPU | Throttles it | CPU stays near the limit, the program is slower |
| Uses too much memory | OOM killer ends the container | Status `oom_killed(137)`, red on the dashboard |
| Creates too many processes | Refuses `fork()` | Process count stays at the limit, e.g. `20/20` |

In all three cases the host and the other containers keep running.

## 6. Keep the changes (optional)

```bash
sudo minibox diff $id              # A added, C changed, D deleted
sudo minibox commit $id myimage    # save as a new image
sudo minibox run myimage sh        # start from it
```

## 7. Stop and clean up

```bash
sudo minibox stop $id      # SIGTERM, then SIGKILL after 10 seconds
sudo minibox ps -a         # stopped containers are still listed
sudo minibox rm $id        # removes its files, cgroup, log and state
```

## Flow in the web control panel

1. `sudo minibox-ui` prints a link with a one-time key and opens the browser.
2. **New container:** choose an image, a size (Small, Medium, Large or No limits), the network and
   any shared folders. The default is no network and no shared folders.
3. The page shows the exact `minibox` command before it runs.
4. **Give it work:** start busy loops, fill memory or launch a fork bomb, and watch usage against
   the limits.
5. Open a shell, read the output, or see what isolates the container.
6. Pause, Stop or Remove. Closing the panel does not stop the containers.

## Flow for grading programs

```bash
sudo minibox judge --setup                                      # once, needs internet
sudo minibox judge examples/judge/tests examples/judge/*.c      # one verdict per test
```

Each solution is compiled in a container, then run in a fresh container per test. The exit code is
0 if all solutions are accepted, 2 if any is not, and 1 for an error.

## Suggested demo order (about 5 minutes)

| # | Show | Command |
|---|---|---|
| 1 | It is a container | `sudo minibox run alpine sh -c 'echo $$; hostname; ps'` |
| 2 | CPU cap | `sudo minibox run -d --cpu 0.5 alpine sh /demo/cpu_hog.sh 2`, then `sudo minibox ps` |
| 3 | OOM kill | `sudo minibox run --mem 64M alpine sh /demo/mem_hog.sh`, then `sudo minibox ps -a` |
| 4 | Fork bomb held | `sudo minibox run -d --pids 20 alpine sh /demo/fork_bomb.sh`, then `sudo minibox ps` |
| 5 | Protection | `sudo minibox run alpine mount -t tmpfs none /mnt` (permission denied) |
| 6 | Everything live | `sudo minibox-dash` or `sudo minibox-ui` |
