#pragma once

#ifndef SOCKET_UTIL_H
#define SOCKET_UTIL_H

#include <cstdint>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <sys/types.h>
#include <fcntl.h>

int create_listen_socket(uint16_t port);

#endif