// Native transport only. One connection per process, never suspended in a transaction.
// Use the stable libpq ABI. SQL and its JSON parameter are always separate.
#include <moonbit.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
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
MOONBIT_FFI_EXPORT moonbit_bytes_t mb_sql(moonbit_bytes_t sql,moonbit_bytes_t data) {
    const char *query=(const char*)sql;
    const char *param=(const char*)data;
    if(!connectdb) load_pq();
    if(db && status(db)!=0){ finish(db);db=NULL; }
    if(!db && tx){if(!strcmp(query,"ROLLBACK")) tx=0;return copy_result("!connection");}
    if(!db) db=connectdb("connect_timeout=3 application_name=moonbridge options='-c statement_timeout=4000 -c lock_timeout=1500 -c idle_in_transaction_session_timeout=6000 -c timezone=UTC'");
    if(!db || status(db)!=0) return copy_result("!connection");
    PGresult *r=execParams(db,query,*param?1:0,NULL,&param,NULL,NULL,0);
    if(!r) return copy_result("!connection");
    int code=resultStatus(r);
    moonbit_bytes_t out;
    if(code==1 || code==2){
        if(!strcmp(query,"BEGIN")) tx=1;
        if(!strcmp(query,"COMMIT")||!strcmp(query,"ROLLBACK")) tx=0;
        out=copy_result(code==2&&ntuples(r)?getvalue(r,0,0):"null");
    }else{
        const char *state=resultErrorField(r,'C');
        fprintf(stderr,"{\"event\":\"db.error\",\"sqlstate\":\"%.5s\"}\n",state?state:"00000");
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
