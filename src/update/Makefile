CC ?= cc
CFLAGS ?= -O2 -std=c99 -Wall -Wextra -Werror
CPPFLAGS ?=
LDFLAGS ?=

CPPFLAGS += -I../lib
SOURCES = main.c merge.c ../lib/keel/proc.c ../lib/keel/fs.c
HEADERS = merge.h ../lib/keel/proc.h ../lib/keel/fs.h

all: keel-update

keel-update: $(SOURCES) $(HEADERS)
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ $(SOURCES) $(LDFLAGS)

clean:
	rm -f keel-update

.PHONY: all clean
