// Native transport only. One connection per process, never suspended in a transaction.
// Transactions must stay synchronous on the cooperative event loop; a suspended
// transaction would let another coroutine run inside the open transaction and
// commit or roll it back. The BEGIN/COMMIT/ROLLBACK state check below fails
// closed on nested transactions instead of silently joining the outer one.
// Use the stable libpq ABI. SQL and its JSON parameter are always separate.
#include <moonbit.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <signal.h>
#ifdef _WIN32
#include <windows.h>
#define symbol(h,n) GetProcAddress(h,n)
#else
#include <dlfcn.h>
#define symbol(h,n) dlsym(h,n)
#endif
typedef struct pg_conn PGconn;
typedef struct pg_result PGresult;
static PGconn *(*connectdb)(const char *);
static int (*status)(const PGconn *);
static void (*finish)(PGconn *);
static PGresult *(*execParams)(PGconn *,const char *,int,const unsigned int *,const char *const *,const int *,const int *,int);
static int (*resultStatus)(const PGresult *);
static int (*ntuples)(const PGresult *);
static char *(*getvalue)(const PGresult *,int,int);
static char *(*resultErrorField)(const PGresult *,int);
static void (*clear)(PGresult *);
static PGconn *db;
static int tx;
static void load_pq(void) {
#ifdef _WIN32
    HMODULE h=LoadLibraryExA("libpq.dll",NULL,LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if(!h && getenv("MB_LIBPQ")) h=LoadLibraryExA(getenv("MB_LIBPQ"),NULL,LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR|LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
#else
    void *h=dlopen("libpq.so.5",RTLD_NOW|RTLD_LOCAL);
#endif
    if(!h){fprintf(stderr,"libpq unavailable\n");exit(70);}
#define LOAD(f) do { *(void **)(&f)=(void *)symbol(h,"PQ" #f); if(!f) exit(70); } while(0)
    LOAD(connectdb);LOAD(status);LOAD(finish);LOAD(execParams);LOAD(resultStatus);
    LOAD(ntuples);LOAD(getvalue);LOAD(resultErrorField);LOAD(clear);
}
static moonbit_bytes_t copy_result(const char *s) {
    size_t n=strlen(s);
    if(n>8388608) return copy_result("!limit");
    moonbit_bytes_t b=moonbit_make_bytes_raw((int32_t)n);
    memcpy(b,s,n);
    return b;
}
static void log_db_error(const char *state, const char *msg) {
    char safe[241];
    size_t j = 0;
    if (msg) {
        for (size_t i = 0; msg[i] && j < sizeof(safe) - 1; i++) {
            unsigned char ch = (unsigned char)msg[i];
            if (ch == '"' || ch == '\\') { if (j < sizeof(safe) - 2) safe[j++] = '\\'; safe[j++] = (char)ch; }
            else if (ch >= 32 && ch != 127) safe[j++] = (char)ch;
        }
    }
    safe[j] = 0;
    fprintf(stderr, "{\"event\":\"db.error\",\"sqlstate\":\"%.5s\",\"message\":\"%s\"}\n", state ? state : "00000", safe);
}
MOONBIT_FFI_EXPORT moonbit_bytes_t mb_sql(moonbit_bytes_t sql,moonbit_bytes_t data) {
    const char *query=(const char*)sql;
    const char *param=(const char*)data;
    if(!connectdb) load_pq();
    if(db && status(db)!=0){ finish(db);db=NULL; }
    if(!db && tx){if(!strcmp(query,"ROLLBACK")) tx=0;return copy_result("!connection");}
    if(!db) db=connectdb("connect_timeout=3 application_name=moonbridge options='-c statement_timeout=4000 -c lock_timeout=1500 -c idle_in_transaction_session_timeout=6000 -c timezone=UTC'");
    if(!db || status(db)!=0) return copy_result("!connection");
    int is_begin=!strcmp(query,"BEGIN");
    int is_end=!strcmp(query,"COMMIT")||!strcmp(query,"ROLLBACK");
    if(is_begin && tx) return copy_result("!transaction:nested");
    if(is_end && !tx) return copy_result("!transaction:inactive");
    PGresult *r=execParams(db,query,*param?1:0,NULL,&param,NULL,NULL,0);
    if(!r) return copy_result("!connection");
    int code=resultStatus(r);
    moonbit_bytes_t out;
    if(code==1 || code==2){
        if(is_begin) tx=1;
        if(is_end) tx=0;
        out=copy_result(code==2&&ntuples(r)?getvalue(r,0,0):"null");
    }else{
        const char *state=resultErrorField(r,'C');
        log_db_error(state, resultErrorField(r,'M'));
        if(state&&!strcmp(state,"23505")) {
            out=copy_result("!conflict");
        } else if(state) {
            char code[16];
            snprintf(code,sizeof(code),"!state:%.5s",state);
            out=copy_result(code);
        } else {
            out=copy_result("!db");
        }
    }
    clear(r);
    return out;
}

// Secret-file convention for container and Kubernetes deployments: the caller
// resolves <NAME>_FILE and passes the path here. Returns a one-byte status
// prefix followed by the secret bytes: 'v' value, 'm' unreadable, 'l' too large
// (over 64 KiB), 'i' invalid content. Secret files may end in CR/LF
// (stripped); empty files and embedded NUL bytes are rejected.
#define MB_SECRET_FILE_MAX 65536
static moonbit_bytes_t secret_bytes(char status, const char *value, size_t len) {
    moonbit_bytes_t out = moonbit_make_bytes_raw((int32_t)(1 + len));
    out[0] = (uint8_t)status;
    if (len > 0) memcpy(out + 1, value, len);
    return out;
}
MOONBIT_FFI_EXPORT moonbit_bytes_t mb_read_secret_file(moonbit_bytes_t path) {
    FILE *f = fopen((const char *)path, "rb");
    if (!f) return secret_bytes('m', NULL, 0);
    char *buf = (char *)malloc(MB_SECRET_FILE_MAX + 1);
    if (!buf) {
        fclose(f);
        return secret_bytes('m', NULL, 0);
    }
    size_t total = 0;
    while (total <= MB_SECRET_FILE_MAX) {
        size_t n = fread(buf + total, 1, MB_SECRET_FILE_MAX + 1 - total, f);
        total += n;
        if (n == 0) break;
    }
    int failed = ferror(f);
    fclose(f);
    if (failed) {
        free(buf);
        return secret_bytes('m', NULL, 0);
    }
    if (total > MB_SECRET_FILE_MAX) {
        free(buf);
        return secret_bytes('l', NULL, 0);
    }
    while (total > 0 && (buf[total - 1] == '\n' || buf[total - 1] == '\r')) total--;
    if (total == 0) {
        free(buf);
        return secret_bytes('i', NULL, 0);
    }
    for (size_t i = 0; i < total; i++) {
        if (buf[i] == '\0') {
            free(buf);
            return secret_bytes('i', NULL, 0);
        }
    }
    moonbit_bytes_t out = secret_bytes('v', buf, total);
    free(buf);
    return out;
}

// Graceful shutdown flag for the API. MoonBit global cancellation signals are
// disabled by server.mbt, which polls this flag to drain before exiting.
static volatile sig_atomic_t mb_shutdown_flag = 0;
#ifdef _WIN32
static BOOL WINAPI mb_shutdown_console(DWORD type) {
    (void)type;
    mb_shutdown_flag = 1;
    return TRUE;
}
#else
static void mb_shutdown_signal(int sig) {
    (void)sig;
    mb_shutdown_flag = 1;
}
#endif
MOONBIT_FFI_EXPORT void mb_shutdown_handler_install(void) {
#ifdef _WIN32
    SetConsoleCtrlHandler(mb_shutdown_console, TRUE);
#else
    signal(SIGTERM, mb_shutdown_signal);
    signal(SIGINT, mb_shutdown_signal);
#endif
}
MOONBIT_FFI_EXPORT int32_t mb_shutdown_requested(void) {
    return mb_shutdown_flag ? 1 : 0;
}
