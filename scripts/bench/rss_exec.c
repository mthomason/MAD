/* Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
 *
 * Tiny process-usage wrapper for the image workload benchmark.  It exists
 * because a forked child of a large Python benchmark process inherits the
 * parent's ru_maxrss peak even across exec, which would make process RSS
 * measurements track the benchmark harness instead of `mad`.  This helper
 * forks and waits itself, so wait4 reports the measured command's own peak.
 * Optional first argument pair: report path and RLIMIT_FSIZE (0 = unlimited).
 * Writes one JSON object to the report path and exits with the child status
 * (re-raising the child's terminating signal).
 */
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static long long now_ns(void) {
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (long long)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

int main(int argc, char **argv) {
	if (argc < 5 || strcmp(argv[3], "--") != 0) {
		fprintf(stderr, "usage: rss_exec REPORT LIMIT_FSIZE -- COMMAND [ARGS...]\n");
		return 2;
	}
	const char *report_path = argv[1];
	long long limit = strtoll(argv[2], NULL, 10);
	char **command = argv + 4;
	long long start = now_ns();
	pid_t pid = fork();
	if (pid < 0) {
		perror("fork");
		return 2;
	}
	if (pid == 0) {
		if (limit > 0) {
			struct rlimit rl;
			rl.rlim_cur = (rlim_t)limit;
			rl.rlim_max = (rlim_t)limit;
			if (setrlimit(RLIMIT_FSIZE, &rl) != 0) {
				perror("setrlimit");
				_exit(126);
			}
		}
		execvp(command[0], command);
		perror(command[0]);
		_exit(127);
	}
	int status = 0;
	struct rusage ru;
	memset(&ru, 0, sizeof(ru));
	if (wait4(pid, &status, 0, &ru) < 0) {
		perror("wait4");
		return 2;
	}
	long long end = now_ns();
	long long maxrss = (long long)ru.ru_maxrss;
#ifndef __APPLE__
	maxrss *= 1024LL;
#endif
	FILE *report = fopen(report_path, "w");
	if (report == NULL) {
		perror(report_path);
		return 2;
	}
	fprintf(report,
		"{\"wall_ns\":%lld,\"cpu_user_ns\":%lld,\"cpu_sys_ns\":%lld,"
		"\"maxrss_bytes\":%lld,\"exit_code\":%d}\n",
		end - start,
		(long long)(ru.ru_utime.tv_sec * 1000000000LL + ru.ru_utime.tv_usec * 1000LL),
		(long long)(ru.ru_stime.tv_sec * 1000000000LL + ru.ru_stime.tv_usec * 1000LL),
		maxrss, WIFEXITED(status) ? WEXITSTATUS(status) : -1);
	fclose(report);
	if (WIFEXITED(status)) {
		return WEXITSTATUS(status);
	}
	if (WIFSIGNALED(status)) {
		int sig = WTERMSIG(status);
		signal(sig, SIG_DFL);
		raise(sig);
		return 128 + sig;
	}
	return 2;
}
