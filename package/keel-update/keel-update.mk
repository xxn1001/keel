KEEL_UPDATE_VERSION = 0.1
KEEL_UPDATE_SITE = $(BR2_EXTERNAL_KEEL_PATH)/src
KEEL_UPDATE_SITE_METHOD = local
# TODO: choose the project license before release.
KEEL_UPDATE_LICENSE = Proprietary
KEEL_UPDATE_INSTALL_STAGING = NO
# ADR-0016: the updater never enters the system root. It is installed into
# $(BINARIES_DIR) and only mkrecovery.sh consumes it.
KEEL_UPDATE_INSTALL_TARGET = NO
KEEL_UPDATE_INSTALL_IMAGES = YES

define KEEL_UPDATE_BUILD_CMDS
	$(TARGET_MAKE_ENV) $(MAKE) -C $(@D)/update clean
	$(TARGET_MAKE_ENV) $(MAKE) -C $(@D)/update \
		CC="$(TARGET_CC)" \
		CFLAGS="$(TARGET_CFLAGS) -std=c99 -Wall -Wextra -Werror" \
		LDFLAGS="$(TARGET_LDFLAGS)"
endef

define KEEL_UPDATE_INSTALL_IMAGES_CMDS
	$(INSTALL) -D -m 0755 $(@D)/update/keel-update $(BINARIES_DIR)/keel-update
endef

$(eval $(generic-package))
