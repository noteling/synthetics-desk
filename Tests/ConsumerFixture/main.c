#include <unistd.h>
#include <fcntl.h>
#include <string.h>
#include <stdint.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <stdlib.h>

int main(int argc, char **argv, char **env) {
    char frame[5], extra, cwd[32];
    uint32_t size;
    if (argc != 1 || *env || !getcwd(cwd, sizeof cwd) || strcmp(cwd, "/")) return 2;
    for (int i=4; i<256; i++) if (fcntl(i,F_GETFD) >= 0) return 3;
    if (recv(3,frame,5,MSG_WAITALL)!=5 || read(3,&extra,1)!=0) return 4;
    memcpy(&size,frame,4);
    if (ntohl(size)!=1) return 5;
    if (write(3,frame,5)!=5 || shutdown(3,SHUT_WR)) return 6;
    switch (frame[4]) {
        case 'E': return 7;
        case 'S': sleep(3); break;
    }
    return 0;
}
