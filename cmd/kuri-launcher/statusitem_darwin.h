#ifndef KURI_STATUS_ITEM_H
#define KURI_STATUS_ITEM_H
void kuriRun(void);
void kuriRender(const char *json);
void kuriTerminate(void);
#ifdef __OBJC__
id kuriInstallTextEditingMonitor(void);
#endif
#endif
