# Http_epoll —— 单线程 epoll + 线程池的静态文件 HTTP 服务器
# 用法：
#   cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build -j
#   ./build/httpd                     # 默认 worker=8，监听 8080（在项目根目录执行，静态文件在 www/）
#   ./build/httpd_p1                  # 对照版本：worker=1（压测对比用）
#   ctest --test-dir build -V         # 线程池单元测试

cmake_minimum_required(VERSION 3.13)
project(http_epoll LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 14)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

add_compile_options(-Wall -Wextra)

option(ENABLE_ASAN "编译期开启 AddressSanitizer + UBSan"  OFF)
option(ENABLE_TSAN "编译期开启 ThreadSanitizer（查线程池数据竞争）" OFF)

if(ENABLE_ASAN)
    add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer -g)
    add_link_options(-fsanitize=address,undefined)
endif()

if(ENABLE_TSAN)
    add_compile_options(-fsanitize=thread -g)
    add_link_options(-fsanitize=thread)
endif()

find_package(Threads REQUIRED)

# 核心实现：按模块分目录（src/<模块>/<名字>.cpp）。以后加模块 = 往这里追加一行
set(CORE_SOURCES
    src/http/http_server.cpp
    src/http/http_util.cpp
    src/net/socket_util.cpp
    src/core/thread_pool.cpp
)

# 头文件目录（头文件与对应 .cpp 放在一起，include 用短名：#include "thread_pool.h"）
set(HTTP_INCLUDE_DIRS
    src/core
    src/net
    src/http
)

# 主程序：worker 数由 -DPOOL_THREADS 决定（默认 8），这样不用改源码就能做 A/B 实验
set(POOL_THREADS 8 CACHE STRING "线程池 worker 数量")
add_executable(httpd src/main.cpp ${CORE_SOURCES})
target_include_directories(httpd PRIVATE ${HTTP_INCLUDE_DIRS})
target_compile_definitions(httpd PRIVATE POOL_THREADS=${POOL_THREADS})
target_link_libraries(httpd PRIVATE Threads::Threads)

# 对照版本：1 个 worker。README 里 pool(8) vs pool(1) 的倍数就来自这两个二进制
add_executable(httpd_p1 src/main.cpp ${CORE_SOURCES})
target_include_directories(httpd_p1 PRIVATE ${HTTP_INCLUDE_DIRS})
target_compile_definitions(httpd_p1 PRIVATE POOL_THREADS=1)
target_link_libraries(httpd_p1 PRIVATE Threads::Threads)

# 线程池单元测试（9 个用例，含一个已知缺陷的复现）
enable_testing()
add_executable(tp_test tests/thread_pool_test.cpp src/core/thread_pool.cpp)
target_include_directories(tp_test PRIVATE src/core)
target_link_libraries(tp_test PRIVATE Threads::Threads)
add_test(NAME thread_pool COMMAND tp_test)
