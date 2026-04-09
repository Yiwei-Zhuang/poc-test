#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/mman.h>

#define SECRET_DATA "这是机密数据：ARM CCA保护测试 - Confidential Data"
#define PAGE_SIZE 4096

void print_memory_info(void) {
    FILE *maps = fopen("/proc/self/maps", "r");
    if (maps) {
        char line[256];
        printf("进程内存映射:\n");
        while (fgets(line, sizeof(line), maps)) {
            if (strstr(line, "heap") || strstr(line, "stack")) {
                printf("  %s", line);
            }
        }
        fclose(maps);
    }
}

int main(int argc, char *argv[]) {
    int is_confidential = (argc > 1 && strcmp(argv[1], "--confidential") == 0);
    
    printf("========================================\n");
    printf("内存测试进程启动\n");
    printf("PID: %d\n", getpid());
    printf("模式: %s\n", is_confidential ? "机密虚拟机 (CVM)" : "普通虚拟机");
    printf("========================================\n\n");
    
    // 在堆上分配内存
    char *heap_data = malloc(PAGE_SIZE);
    if (!heap_data) {
        perror("malloc failed");
        return 1;
    }
    
    strcpy(heap_data, SECRET_DATA);
    printf("✓ 已在堆内存写入机密数据\n");
    printf("  数据内容: %s\n", heap_data);
    printf("  堆地址: %p\n", (void*)heap_data);
    
    // 使用mmap分配内存页
    void *mmap_data = mmap(NULL, PAGE_SIZE, 
                           PROT_READ | PROT_WRITE,
                           MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (mmap_data == MAP_FAILED) {
        perror("mmap failed");
        free(heap_data);
        return 1;
    }
    
    strcpy((char*)mmap_data, SECRET_DATA);
    printf("✓ 已在mmap内存页写入机密数据\n");
    printf("  数据内容: %s\n", (char*)mmap_data);
    printf("  mmap地址: %p\n", mmap_data);
    
    // 打印内存映射信息
    printf("\n");
    print_memory_info();
    
    printf("\n保持进程运行，等待外部读取尝试...\n");
    printf("按 Ctrl+C 终止进程\n");
    
    // 保持进程运行
    while(1) {
        sleep(1);
        // 定期刷新数据，确保数据在内存中
        strcpy(heap_data, SECRET_DATA);
        strcpy((char*)mmap_data, SECRET_DATA);
    }
    
    munmap(mmap_data, PAGE_SIZE);
    free(heap_data);
    return 0;
}
