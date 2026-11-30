/*
 * proton-firesafe-launch: run proton-firesafe for launchd, and wait for it.
 *
 * macOS lets a launchd job read and write external disks only if the
 * program responsible for the job has Full Disk Access. For a shell script
 * that program is the shell, so granting it would cover every shell script
 * that launchd runs. This launcher stays running while proton-firesafe
 * does, as cron does for its jobs, which makes it the responsible program:
 * Full Disk Access can then be granted to it alone.
 *
 * The script's path is compiled in, so that the launcher cannot be used to
 * run anything else with that access.
 *
 * Copyright (c) 2026 Joe Abley
 *
 * Permission to use, copy, modify, and distribute this software for any
 * purpose with or without fee is hereby granted, provided that the above
 * copyright notice and this permission notice appear in all copies.
 *
 * THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
 * WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
 * MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
 * ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
 * WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
 * ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
 * OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
 *
 * Where any part of this software is not protected by copyright, the
 * author claims no rights in it, and anyone may use, copy, modify and
 * distribute it for any purpose without restriction. The disclaimer
 * above applies to it too.
 */

#include <err.h>
#include <errno.h>
#include <spawn.h>
#include <sys/types.h>
#include <sys/wait.h>

#ifndef SCRIPT
#error "build with -DSCRIPT='\"/path/to/proton-firesafe\"'"
#endif

extern char **environ;

int
main(int argc, char *argv[])
{
	pid_t pid;
	int error, status;

	(void)argc;
	argv[0] = SCRIPT;
	error = posix_spawn(&pid, SCRIPT, NULL, NULL, argv, environ);
	if (error != 0) {
		errno = error;
		err(127, "%s", SCRIPT);
	}

	while (waitpid(pid, &status, 0) == -1)
		if (errno != EINTR)
			err(1, "waitpid");

	if (WIFEXITED(status))
		return WEXITSTATUS(status);
	if (WIFSIGNALED(status))
		return 128 + WTERMSIG(status);
	return 1;
}
