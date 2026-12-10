#import <Foundation/Foundation.h>
#import <libproc.h>
#import <sys/proc.h>

static inline NSTimeInterval CCPetsProcessStartedAt(pid_t pid) {
    struct proc_bsdinfo info;
    if (pid <= 1 || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)
        || info.pbi_status == SZOMB) return 0;
    return info.pbi_start_tvsec + info.pbi_start_tvusec / 1e6;
}
