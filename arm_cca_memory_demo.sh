#!/bin/bash

# ARM CCA 内存访问演示脚本
# 演示普通VM和机密虚拟机的内存保护差异

set -e

echo "=========================================="
echo "ARM CCA 内存访问演示脚本"
echo "=========================================="
echo

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# 检查是否为root权限
if [ "$EUID" -ne 0 ]; then 
    echo -e "${RED}错误：此脚本需要root权限来访问/proc/$PID/mem${NC}"
    echo "请使用: sudo $0"
    exit 1
fi

# 检查ARM CCA支持
echo "检查ARM CCA支持..."
if [ -d "/sys/kernel/debug/kvm" ]; then
    if grep -q "cca" /sys/kernel/debug/kvm 2>/dev/null || [ -d "/sys/devices/virtual/misc/measurement" ]; then
        echo -e "${GREEN}✓ 检测到ARM CCA支持${NC}"
    else
        echo -e "${YELLOW}⚠ 未检测到明显的ARM CCA支持，但脚本仍可运行${NC}"
    fi
else
    echo -e "${YELLOW}⚠ 无法验证ARM CCA支持状态${NC}"
fi
echo

# 创建测试程序
cat > /tmp/memory_test.c << 'EOF'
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
EOF

# 编译测试程序
echo "编译测试程序..."
gcc -o /tmp/memory_test /tmp/memory_test.c -no-pie
if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ 测试程序编译成功${NC}"
else
    echo -e "${RED}✗ 测试程序编译失败${NC}"
    exit 1
fi
echo

# 函数：尝试从宿主机读取目标进程内存
read_process_memory() {
    local target_pid=$1
    local test_name=$2
    
    echo "========================================"
    echo "测试: $test_name"
    echo "目标PID: $target_pid"
    echo "========================================"
    
    if [ ! -d "/proc/$target_pid" ]; then
        echo -e "${RED}✗ 目标进程不存在${NC}"
        return 1
    fi
    
    # 检查maps文件
    echo -e "\n--- 检查 /proc/$target_pid/maps ---"
    if [ -r "/proc/$target_pid/maps" ]; then
        echo -e "${GREEN}✓ 可以读取maps文件${NC}"
        echo "内存映射片段:"
        grep -E "(heap|stack|[0-9a-f]{8,}-[0-9a-f]{8,})" /proc/$target_pid/maps | head -10
        
        # 尝试提取内存地址范围
        heap_addr=$(grep -E "\[heap\]" /proc/$target_pid/maps | head -1 | awk '{print $1}')
        echo "堆内存地址范围: $heap_addr"
    else
        echo -e "${YELLOW}⚠ 无法读取maps文件${NC}"
    fi
    
    # 尝试读取mem文件
    echo -e "\n--- 尝试读取 /proc/$target_pid/mem ---"
    if [ -r "/proc/$target_pid/mem" ]; then
        echo -e "${GREEN}✓ 可以访问mem文件${NC}"
        
        # 尝试读取堆内存
        if [ -n "$heap_addr" ]; then
            start_addr=$(echo $heap_addr | cut -d'-' -f1)
            # 将十六进制地址转换为十进制
            offset=$((16#$start_addr))
            echo "尝试读取堆内存 (偏移: $offset 字节)..."
            
            # 使用dd读取内存
            dd if=/proc/$target_pid/mem bs=1 count=256 skip=$offset 2>/dev/null | hexdump -C | head -5
            
            # 尝试直接读取为文本
            echo -e "\n尝试读取为文本:"
            dd if=/proc/$target_pid/mem bs=1 count=100 skip=$offset 2>/dev/null | strings || echo "无法读取为文本数据"
        fi
        
        # 尝试读取整个进程内存空间（小范围）
        echo -e "\n搜索机密数据模式..."
        if grep -q "机密数据" /proc/$target_pid/mem 2>/dev/null; then
            echo -e "${GREEN}✓ 在内存中发现明文机密数据！${NC}"
            echo "数据片段:"
            strings /proc/$target_pid/mem 2>/dev/null | grep -A 2 -B 2 "机密数据" | head -10
        else
            echo -e "${RED}✗ 未找到明文机密数据（可能被加密或保护）${NC}"
        fi
    else
        echo -e "${YELLOW}⚠ 无法访问mem文件（权限不足或内存受保护）${NC}"
    fi
    
    echo
}

# 函数：启动测试进程
start_test_process() {
    local mode=$1
    local process_name=$2
    
    echo "========================================"
    echo "启动 $mode 测试进程"
    echo "========================================"
    
    if [ "$mode" == "confidential" ]; then
        # 模拟机密虚拟机环境
        export CONFIDENTIAL_COMPUTE=1
        /tmp/memory_test --confidential &
    else
        # 普通虚拟机环境
        /tmp/memory_test &
    fi
    
    local pid=$!
    echo "进程已启动，PID: $pid"
    echo "$pid" > "/tmp/${process_name}.pid"
    
    # 等待进程初始化
    sleep 3
    
    if ps -p $pid > /dev/null 2>&1; then
        echo -e "${GREEN}✓ 进程运行正常${NC}"
        return $pid
    else
        echo -e "${RED}✗ 进程启动失败${NC}"
        return 1
    fi
}

# 函数：停止测试进程
stop_test_process() {
    local pid_file=$1
    local process_name=$2
    
    if [ -f "$pid_file" ]; then
        local pid=$(cat "$pid_file")
        if ps -p $pid > /dev/null 2>&1; then
            echo "停止 $process_name 进程 (PID: $pid)..."
            kill $pid 2>/dev/null || true
            sleep 1
            kill -9 $pid 2>/dev/null || true
        fi
        rm -f "$pid_file"
    fi
}

# 主测试流程
echo "开始内存访问测试..."
echo

# 清理之前的测试进程
stop_test_process "/tmp/normal_vm.pid" "普通VM"
stop_test_process "/tmp/confidential_vm.pid" "机密VM"

# 测试1：普通虚拟机
echo "=========================================="
echo "测试 1: 普通虚拟机内存访问"
echo "=========================================="
start_test_process "normal" "普通VM"
if [ $? -ne 1 ]; then
    normal_pid=$(cat /tmp/normal_vm.pid)
    sleep 2
    read_process_memory $normal_pid "普通虚拟机内存读取"
fi
echo

# 等待一段时间
sleep 2

# 测试2：机密虚拟机
echo "=========================================="
echo "测试 2: 机密虚拟机 (CVM) 内存访问"
echo "=========================================="
start_test_process "confidential" "机密VM"
if [ $? -ne 1 ]; then
    confidential_pid=$(cat /tmp/confidential_vm.pid)
    sleep 2
    read_process_memory $confidential_pid "机密虚拟机内存读取"
fi
echo

# 生成对比报告
echo "=========================================="
echo "测试结果对比"
echo "=========================================="
echo
echo "普通虚拟机:"
echo "  - 宿主机通常可以直接读取/proc/\$PID/mem"
echo "  - 内存数据以明文形式存储"
echo "  - 缺乏硬件级内存加密保护"
echo
echo "机密虚拟机 (CVM):"
echo "  - 宿主机无法直接读取加密内存区域"
echo "  - 内存数据由硬件实时加密"
echo "  - 提供ARM CPA/RME硬件级保护"
echo

# 清理
echo "清理测试环境..."
stop_test_process "/tmp/normal_vm.pid" "普通VM"
stop_test_process "/tmp/confidential_vm.pid" "机密VM"
rm -f /tmp/memory_test /tmp/memory_test.c
echo -e "${GREEN}✓ 清理完成${NC}"
echo

echo "=========================================="
echo "演示完成"
echo "=========================================="
echo
echo "注意事项:"
echo "1. 此演示需要在支持ARM CCA的硬件/模拟器上运行"
echo "2. 在真实CVM环境中，机密虚拟机的内存应该无法被读取"
echo "3. 在非CVM环境中，两个测试的结果可能相似"
echo "4. 需要 root 权限来访问 /proc/\$PID/mem"
