#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <wayland-client.h>

#include "ext-data-control-v1-client-protocol.h"
#include "wlr-data-control-unstable-v1-client-protocol.h"

#define MIME_URI_LIST "text/uri-list"
#define MIME_GNOME_COPIED "x-special/gnome-copied-files"
#define SEND_TIMEOUT_MS 5000

struct buffer {
	char *data;
	size_t len;
	size_t cap;
};

struct app_state {
	struct wl_display *display;
	struct wl_registry *registry;
	struct wl_seat *seat;
	struct ext_data_control_manager_v1 *ext_manager;
	struct ext_data_control_device_v1 *ext_device;
	struct ext_data_control_source_v1 *ext_source;
	struct zwlr_data_control_manager_v1 *wlr_manager;
	struct zwlr_data_control_device_v1 *wlr_device;
	struct zwlr_data_control_source_v1 *wlr_source;
	struct buffer uri_list;
	struct buffer gnome_copied;
	bool running;
};

static volatile sig_atomic_t g_stop = 0;

static void handle_signal(int sig) {
	(void)sig;
	g_stop = 1;
}

static bool buf_reserve(struct buffer *b, size_t extra) {
	if (extra > SIZE_MAX - b->len - 1) {
		return false;
	}
	size_t need = b->len + extra + 1;
	if (need <= b->cap) {
		return true;
	}
	size_t new_cap = b->cap ? b->cap : 256;
	while (new_cap < need) {
		if (new_cap > SIZE_MAX / 2) {
			new_cap = need;
			break;
		}
		new_cap *= 2;
	}
	char *p = realloc(b->data, new_cap);
	if (!p) {
		return false;
	}
	b->data = p;
	b->cap = new_cap;
	return true;
}

static bool buf_append_mem(struct buffer *b, const char *s, size_t n) {
	if (!buf_reserve(b, n)) {
		return false;
	}
	memcpy(b->data + b->len, s, n);
	b->len += n;
	b->data[b->len] = '\0';
	return true;
}

static bool buf_append_str(struct buffer *b, const char *s) {
	return buf_append_mem(b, s, strlen(s));
}

static bool is_uri_unreserved_or_slash(unsigned char c) {
	return (c >= 'A' && c <= 'Z') ||
		(c >= 'a' && c <= 'z') ||
		(c >= '0' && c <= '9') ||
		c == '-' || c == '.' || c == '_' || c == '~' || c == '/';
}

/*
 * Normalize a path into a lexical absolute path without dereferencing symlinks.
 * Collapses duplicate slashes, removes "." segments, and resolves ".." segments.
 */
static char *normalize_abs_path(const char *input) {
	if (!input || input[0] == '\0') {
		return NULL;
	}

	char *combined = NULL;
	if (input[0] == '/') {
		combined = strdup(input);
		if (!combined) {
			return NULL;
		}
	} else {
		size_t cap = PATH_MAX;
		char *cwd = NULL;
		for (;;) {
			cwd = malloc(cap);
			if (!cwd) {
				return NULL;
			}
			if (getcwd(cwd, cap)) {
				break;
			}
			free(cwd);
			if (errno != ERANGE || cap > (1u << 20)) {
				return NULL;
			}
			cap *= 2;
		}
		size_t cwd_len = strlen(cwd);
		size_t in_len = strlen(input);
		combined = malloc(cwd_len + 1 + in_len + 1);
		if (!combined) {
			free(cwd);
			return NULL;
		}
		memcpy(combined, cwd, cwd_len);
		combined[cwd_len] = '/';
		memcpy(combined + cwd_len + 1, input, in_len + 1);
		free(cwd);
	}

	size_t max_parts = 1;
	for (const char *p = combined; *p; p++) {
		if (*p == '/') {
			max_parts++;
		}
	}

	const char **parts = calloc(max_parts, sizeof(*parts));
	size_t *part_lens = calloc(max_parts, sizeof(*part_lens));
	if (!parts || !part_lens) {
		free(parts);
		free(part_lens);
		free(combined);
		return NULL;
	}

	size_t count = 0;
	const char *p = combined;
	while (*p) {
		while (*p == '/') {
			p++;
		}
		if (!*p) {
			break;
		}
		const char *start = p;
		while (*p && *p != '/') {
			p++;
		}
		size_t len = (size_t)(p - start);
		if (len == 1 && start[0] == '.') {
			continue;
		}
		if (len == 2 && start[0] == '.' && start[1] == '.') {
			if (count > 0) {
				count--;
			}
			continue;
		}
		parts[count] = start;
		part_lens[count] = len;
		count++;
	}

	size_t out_len = 0;
	if (count == 0) {
		out_len = 1;
	} else {
		for (size_t i = 0; i < count; i++) {
			out_len += 1 + part_lens[i];
		}
	}

	char *out = malloc(out_len + 1);
	if (!out) {
		free(parts);
		free(part_lens);
		free(combined);
		return NULL;
	}

	if (count == 0) {
		out[0] = '/';
		out[1] = '\0';
	} else {
		size_t pos = 0;
		for (size_t i = 0; i < count; i++) {
			out[pos++] = '/';
			memcpy(out + pos, parts[i], part_lens[i]);
			pos += part_lens[i];
		}
		out[pos] = '\0';
	}

	free(parts);
	free(part_lens);
	free(combined);
	return out;
}

static bool append_file_uri(struct buffer *b, const char *abs_path) {
	static const char hex[] = "0123456789ABCDEF";
	if (!buf_append_str(b, "file://")) {
		return false;
	}
	for (const unsigned char *p = (const unsigned char *)abs_path; *p; p++) {
		unsigned char c = *p;
		if (is_uri_unreserved_or_slash(c)) {
			char ch = (char)c;
			if (!buf_append_mem(b, &ch, 1)) {
				return false;
			}
		} else {
			char enc[3] = { '%', hex[c >> 4], hex[c & 0x0F] };
			if (!buf_append_mem(b, enc, 3)) {
				return false;
			}
		}
	}
	return true;
}

static bool build_payloads(int count, char **paths, struct buffer *uri_list, struct buffer *gnome_copied) {
	if (!buf_append_str(gnome_copied, "copy")) {
		return false;
	}

	for (int i = 0; i < count; i++) {
		const char *raw = paths[i];
		if (!raw || raw[0] == '\0') {
			fprintf(stderr, "wl-copy-files: empty path argument\n");
			return false;
		}

		struct stat st;
		if (lstat(raw, &st) != 0) {
			fprintf(stderr, "wl-copy-files: %s: %s\n", raw, strerror(errno));
			return false;
		}

		char *abs_path = normalize_abs_path(raw);
		if (!abs_path) {
			fprintf(stderr, "wl-copy-files: failed to normalize path: %s\n", raw);
			return false;
		}

		if (!append_file_uri(uri_list, abs_path) || !buf_append_str(uri_list, "\r\n")) {
			free(abs_path);
			fprintf(stderr, "wl-copy-files: out of memory\n");
			return false;
		}

		if (!buf_append_str(gnome_copied, "\n") || !append_file_uri(gnome_copied, abs_path)) {
			free(abs_path);
			fprintf(stderr, "wl-copy-files: out of memory\n");
			return false;
		}

		free(abs_path);
	}

	return true;
}

static void write_all_nonblocking(int fd, const char *data, size_t len) {
	int flags = fcntl(fd, F_GETFL, 0);
	if (flags >= 0) {
		(void)fcntl(fd, F_SETFL, flags | O_NONBLOCK);
	}

	size_t offset = 0;
	while (offset < len) {
		ssize_t n = write(fd, data + offset, len - offset);
		if (n > 0) {
			offset += (size_t)n;
			continue;
		}
		if (n < 0 && errno == EINTR) {
			continue;
		}
		if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
			struct pollfd pfd = { .fd = fd, .events = POLLOUT };
			int pr = poll(&pfd, 1, SEND_TIMEOUT_MS);
			if (pr <= 0) {
				break;
			}
			continue;
		}
		break;
	}
	close(fd);
}

static void serve_mime(struct app_state *state, const char *mime_type, int32_t fd) {
	if (strcmp(mime_type, MIME_URI_LIST) == 0) {
		write_all_nonblocking(fd, state->uri_list.data, state->uri_list.len);
	} else if (strcmp(mime_type, MIME_GNOME_COPIED) == 0) {
		write_all_nonblocking(fd, state->gnome_copied.data, state->gnome_copied.len);
	} else {
		close(fd);
	}
}

/* ext_data_control_v1 listeners */

static void ext_source_send(void *data, struct ext_data_control_source_v1 *source,
                            const char *mime_type, int32_t fd) {
	(void)source;
	serve_mime(data, mime_type, fd);
}

static void ext_source_cancelled(void *data, struct ext_data_control_source_v1 *source) {
	(void)source;
	struct app_state *state = data;
	state->running = false;
}

static const struct ext_data_control_source_v1_listener ext_source_listener = {
	.send = ext_source_send,
	.cancelled = ext_source_cancelled,
};

static void ext_device_data_offer(void *data, struct ext_data_control_device_v1 *device,
                                  struct ext_data_control_offer_v1 *id) {
	(void)data;
	(void)device;
	if (id) {
		ext_data_control_offer_v1_destroy(id);
	}
}

static void ext_device_selection(void *data, struct ext_data_control_device_v1 *device,
                                 struct ext_data_control_offer_v1 *id) {
	(void)data;
	(void)device;
	(void)id;
}

static void ext_device_finished(void *data, struct ext_data_control_device_v1 *device) {
	(void)device;
	struct app_state *state = data;
	state->running = false;
}

static void ext_device_primary_selection(void *data, struct ext_data_control_device_v1 *device,
                                         struct ext_data_control_offer_v1 *id) {
	(void)data;
	(void)device;
	(void)id;
}

static const struct ext_data_control_device_v1_listener ext_device_listener = {
	.data_offer = ext_device_data_offer,
	.selection = ext_device_selection,
	.finished = ext_device_finished,
	.primary_selection = ext_device_primary_selection,
};

/* zwlr_data_control_unstable_v1 fallback listeners */

static void wlr_source_send(void *data, struct zwlr_data_control_source_v1 *source,
                            const char *mime_type, int32_t fd) {
	(void)source;
	serve_mime(data, mime_type, fd);
}

static void wlr_source_cancelled(void *data, struct zwlr_data_control_source_v1 *source) {
	(void)source;
	struct app_state *state = data;
	state->running = false;
}

static const struct zwlr_data_control_source_v1_listener wlr_source_listener = {
	.send = wlr_source_send,
	.cancelled = wlr_source_cancelled,
};

static void wlr_device_data_offer(void *data, struct zwlr_data_control_device_v1 *device,
                                  struct zwlr_data_control_offer_v1 *id) {
	(void)data;
	(void)device;
	if (id) {
		zwlr_data_control_offer_v1_destroy(id);
	}
}

static void wlr_device_selection(void *data, struct zwlr_data_control_device_v1 *device,
                                 struct zwlr_data_control_offer_v1 *id) {
	(void)data;
	(void)device;
	(void)id;
}

static void wlr_device_finished(void *data, struct zwlr_data_control_device_v1 *device) {
	(void)device;
	struct app_state *state = data;
	state->running = false;
}

static void wlr_device_primary_selection(void *data, struct zwlr_data_control_device_v1 *device,
                                         struct zwlr_data_control_offer_v1 *id) {
	(void)data;
	(void)device;
	(void)id;
}

static const struct zwlr_data_control_device_v1_listener wlr_device_listener = {
	.data_offer = wlr_device_data_offer,
	.selection = wlr_device_selection,
	.finished = wlr_device_finished,
	.primary_selection = wlr_device_primary_selection,
};

static void registry_global(void *data, struct wl_registry *registry, uint32_t name,
                            const char *interface, uint32_t version) {
	struct app_state *state = data;
	if (!state->seat && strcmp(interface, wl_seat_interface.name) == 0) {
		state->seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
	} else if (!state->ext_manager &&
	           strcmp(interface, ext_data_control_manager_v1_interface.name) == 0) {
		state->ext_manager = wl_registry_bind(registry, name,
		                                      &ext_data_control_manager_v1_interface, 1);
	} else if (!state->wlr_manager &&
	           strcmp(interface, zwlr_data_control_manager_v1_interface.name) == 0) {
		uint32_t bind_ver = version < 2 ? version : 2;
		state->wlr_manager = wl_registry_bind(registry, name,
		                                      &zwlr_data_control_manager_v1_interface, bind_ver);
	}
}

static void registry_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
	(void)data;
	(void)registry;
	(void)name;
}

static const struct wl_registry_listener registry_listener = {
	.global = registry_global,
	.global_remove = registry_global_remove,
};

static void cleanup_wayland(struct app_state *state) {
	if (state->ext_source) {
		ext_data_control_source_v1_destroy(state->ext_source);
	}
	if (state->ext_device) {
		ext_data_control_device_v1_destroy(state->ext_device);
	}
	if (state->ext_manager) {
		ext_data_control_manager_v1_destroy(state->ext_manager);
	}
	if (state->wlr_source) {
		zwlr_data_control_source_v1_destroy(state->wlr_source);
	}
	if (state->wlr_device) {
		zwlr_data_control_device_v1_destroy(state->wlr_device);
	}
	if (state->wlr_manager) {
		zwlr_data_control_manager_v1_destroy(state->wlr_manager);
	}
	if (state->seat) {
		wl_seat_destroy(state->seat);
	}
	if (state->registry) {
		wl_registry_destroy(state->registry);
	}
	if (state->display) {
		wl_display_disconnect(state->display);
	}
}

static void write_best_effort(int fd, const void *buf, size_t len) {
	const char *p = buf;
	size_t off = 0;
	while (off < len) {
		ssize_t n = write(fd, p + off, len - off);
		if (n > 0) {
			off += (size_t)n;
		} else if (n < 0 && errno == EINTR) {
			continue;
		} else {
			break;
		}
	}
}

static void report_ready(int ready_fd, const char *err_msg) {
	if (ready_fd < 0) {
		if (err_msg) {
			fprintf(stderr, "wl-copy-files: %s\n", err_msg);
		}
		return;
	}
	if (!err_msg) {
		char ok = 0;
		write_best_effort(ready_fd, &ok, 1);
	} else {
		char status = 1;
		write_best_effort(ready_fd, &status, 1);
		write_best_effort(ready_fd, err_msg, strlen(err_msg));
	}
	close(ready_fd);
}

static void redirect_stdio_devnull(void) {
	int devnull = open("/dev/null", O_RDWR);
	if (devnull < 0) {
		return;
	}
	(void)dup2(devnull, STDIN_FILENO);
	(void)dup2(devnull, STDOUT_FILENO);
	(void)dup2(devnull, STDERR_FILENO);
	if (devnull > STDERR_FILENO) {
		close(devnull);
	}
}

static int run_clipboard_server(struct app_state *state, int ready_fd, bool daemonize) {
	signal(SIGPIPE, SIG_IGN);

	struct sigaction sa;
	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = handle_signal;
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);

	state->display = wl_display_connect(NULL);
	if (!state->display) {
		report_ready(ready_fd, "failed to connect to Wayland display (is WAYLAND_DISPLAY set?)");
		return 1;
	}

	state->registry = wl_display_get_registry(state->display);
	wl_registry_add_listener(state->registry, &registry_listener, state);
	if (wl_display_roundtrip(state->display) < 0) {
		report_ready(ready_fd, "Wayland registry roundtrip failed");
		cleanup_wayland(state);
		return 1;
	}

	if (!state->seat) {
		report_ready(ready_fd, "Wayland compositor advertised no wl_seat");
		cleanup_wayland(state);
		return 1;
	}

	if (state->ext_manager) {
		state->ext_device = ext_data_control_manager_v1_get_data_device(state->ext_manager, state->seat);
		ext_data_control_device_v1_add_listener(state->ext_device, &ext_device_listener, state);

		state->ext_source = ext_data_control_manager_v1_create_data_source(state->ext_manager);
		ext_data_control_source_v1_add_listener(state->ext_source, &ext_source_listener, state);
		ext_data_control_source_v1_offer(state->ext_source, MIME_URI_LIST);
		ext_data_control_source_v1_offer(state->ext_source, MIME_GNOME_COPIED);
		ext_data_control_device_v1_set_selection(state->ext_device, state->ext_source);
	} else if (state->wlr_manager) {
		state->wlr_device = zwlr_data_control_manager_v1_get_data_device(state->wlr_manager, state->seat);
		zwlr_data_control_device_v1_add_listener(state->wlr_device, &wlr_device_listener, state);

		state->wlr_source = zwlr_data_control_manager_v1_create_data_source(state->wlr_manager);
		zwlr_data_control_source_v1_add_listener(state->wlr_source, &wlr_source_listener, state);
		zwlr_data_control_source_v1_offer(state->wlr_source, MIME_URI_LIST);
		zwlr_data_control_source_v1_offer(state->wlr_source, MIME_GNOME_COPIED);
		zwlr_data_control_device_v1_set_selection(state->wlr_device, state->wlr_source);
	} else {
		report_ready(ready_fd, "Wayland compositor supports neither ext-data-control-v1 nor wlr-data-control-v1");
		cleanup_wayland(state);
		return 1;
	}

	if (wl_display_roundtrip(state->display) < 0) {
		report_ready(ready_fd, "Wayland set_selection roundtrip failed");
		cleanup_wayland(state);
		return 1;
	}

	report_ready(ready_fd, NULL);
	if (daemonize) {
		redirect_stdio_devnull();
	}

	state->running = true;
	int wl_fd = wl_display_get_fd(state->display);
	while (state->running && !g_stop) {
		while (wl_display_prepare_read(state->display) != 0) {
			if (wl_display_dispatch_pending(state->display) < 0) {
				state->running = false;
				break;
			}
		}
		if (!state->running || g_stop) {
			wl_display_cancel_read(state->display);
			break;
		}
		if (wl_display_flush(state->display) < 0 && errno != EAGAIN) {
			wl_display_cancel_read(state->display);
			break;
		}
		struct pollfd pfd = { .fd = wl_fd, .events = POLLIN };
		int pr = poll(&pfd, 1, -1);
		if (pr < 0) {
			wl_display_cancel_read(state->display);
			if (errno == EINTR) {
				continue;
			}
			break;
		}
		if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) {
			wl_display_cancel_read(state->display);
			break;
		}
		if (wl_display_read_events(state->display) < 0) {
			break;
		}
		if (wl_display_dispatch_pending(state->display) < 0) {
			break;
		}
	}

	cleanup_wayland(state);
	return 0;
}

static void usage(FILE *out) {
	fprintf(out,
		"Usage: wl-copy-files [OPTIONS] [--] <path>...\n"
		"\n"
		"Copy one or more files onto the Wayland system clipboard, advertising both\n"
		"text/uri-list (RFC 2483) and x-special/gnome-copied-files.\n"
		"\n"
		"Options:\n"
		"  -f, --foreground       Stay in the foreground instead of daemonizing\n"
		"      --print-uri-list   Print the text/uri-list payload and exit\n"
		"      --print-gnome      Print the x-special/gnome-copied-files payload and exit\n"
		"  -h, --help             Show this help message\n");
}

int main(int argc, char **argv) {
	bool foreground = false;
	bool print_uri_list = false;
	bool print_gnome = false;

	int argi = 1;
	while (argi < argc) {
		const char *arg = argv[argi];
		if (strcmp(arg, "--") == 0) {
			argi++;
			break;
		}
		if (strcmp(arg, "-f") == 0 || strcmp(arg, "--foreground") == 0) {
			foreground = true;
			argi++;
		} else if (strcmp(arg, "--print-uri-list") == 0) {
			print_uri_list = true;
			argi++;
		} else if (strcmp(arg, "--print-gnome") == 0) {
			print_gnome = true;
			argi++;
		} else if (strcmp(arg, "-h") == 0 || strcmp(arg, "--help") == 0) {
			usage(stdout);
			return 0;
		} else if (arg[0] == '-' && arg[1] != '\0') {
			fprintf(stderr, "wl-copy-files: unknown option: %s\n", arg);
			return 2;
		} else {
			break;
		}
	}

	int file_count = argc - argi;
	if (file_count <= 0) {
		fprintf(stderr, "wl-copy-files: at least one file path is required\n");
		return 2;
	}

	struct app_state state;
	memset(&state, 0, sizeof(state));

	if (!build_payloads(file_count, argv + argi, &state.uri_list, &state.gnome_copied)) {
		free(state.uri_list.data);
		free(state.gnome_copied.data);
		return 1;
	}

	if (print_uri_list || print_gnome) {
		if (print_uri_list) {
			fwrite(state.uri_list.data, 1, state.uri_list.len, stdout);
		}
		if (print_gnome) {
			fwrite(state.gnome_copied.data, 1, state.gnome_copied.len, stdout);
		}
		free(state.uri_list.data);
		free(state.gnome_copied.data);
		return 0;
	}

	if (foreground) {
		int rc = run_clipboard_server(&state, -1, false);
		free(state.uri_list.data);
		free(state.gnome_copied.data);
		return rc;
	}

	int ready_pipe[2];
	if (pipe(ready_pipe) != 0) {
		perror("wl-copy-files: pipe");
		free(state.uri_list.data);
		free(state.gnome_copied.data);
		return 1;
	}
	(void)fcntl(ready_pipe[0], F_SETFD, FD_CLOEXEC);
	(void)fcntl(ready_pipe[1], F_SETFD, FD_CLOEXEC);

	pid_t first = fork();
	if (first < 0) {
		perror("wl-copy-files: fork");
		close(ready_pipe[0]);
		close(ready_pipe[1]);
		free(state.uri_list.data);
		free(state.gnome_copied.data);
		return 1;
	}

	if (first == 0) {
		close(ready_pipe[0]);
		(void)setsid();
		pid_t second = fork();
		if (second < 0) {
			report_ready(ready_pipe[1], "second fork failed");
			_exit(1);
		}
		if (second > 0) {
			_exit(0);
		}
		int rc = run_clipboard_server(&state, ready_pipe[1], true);
		free(state.uri_list.data);
		free(state.gnome_copied.data);
		_exit(rc);
	}

	close(ready_pipe[1]);
	while (waitpid(first, NULL, 0) < 0 && errno == EINTR) {
	}

	char msg[512];
	ssize_t n = read(ready_pipe[0], msg, sizeof(msg) - 1);
	close(ready_pipe[0]);
	free(state.uri_list.data);
	free(state.gnome_copied.data);

	if (n <= 0) {
		fprintf(stderr, "wl-copy-files: clipboard daemon exited unexpectedly\n");
		return 1;
	}
	if (msg[0] == 0) {
		return 0;
	}
	msg[n] = '\0';
	fprintf(stderr, "wl-copy-files: %s\n", msg + 1);
	return 1;
}
