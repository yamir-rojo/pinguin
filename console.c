#include <windows.h>
#include <psapi.h>
#include <stdint.h>
#include <conio.h>
#include <stdio.h>

typedef struct { uint8_t *data; int64_t len; } Bytes;

int64_t resident_bytes(void) {
    PROCESS_MEMORY_COUNTERS info;
    if (!GetProcessMemoryInfo(GetCurrentProcess(), &info, sizeof info)) return -1;
    return (int64_t)info.WorkingSetSize;
}

// Keep the network loop responsive while the operator types a partial line.
int32_t console_line(Bytes output) {
    static char line[256];
    static int length;
    static int overflow;
    HANDLE input = GetStdHandle(STD_INPUT_HANDLE);
    DWORD type = GetFileType(input);
    for (int i = 0; i < 256; ++i) {
        unsigned char ch;
        if (type == FILE_TYPE_PIPE) {
            DWORD available, received;
            if (!PeekNamedPipe(input, NULL, 0, NULL, &available, NULL) || !available ||
                !ReadFile(input, &ch, 1, &received, NULL) || !received) return 0;
        } else if (type == FILE_TYPE_CHAR) {
            DWORD mode;
            if (!GetConsoleMode(input, &mode) || !_kbhit()) return 0;
            int key = _getch();
            if (key == 0 || key == 224) { _getch(); continue; }
            ch = (unsigned char)key;
            if (ch == 8 && length > 0) {
                --length;
                fputs("\b \b", stdout);
                fflush(stdout);
                continue;
            }
            if (ch == 13) putchar('\n');
            else if (ch >= 32 && length < sizeof line) putchar(ch);
            fflush(stdout);
        } else return 0;
        if (ch == '\r' || ch == '\n') {
            int count = overflow || length > output.len ? -1 : length;
            if (count > 0) memcpy(output.data, line, count);
            length = overflow = 0;
            if (count) return count;
        } else if (length < sizeof line) line[length++] = ch;
        else overflow = 1;
    }
    return 0;
}
