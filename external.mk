include $(BR2_EXTERNAL_KEEL_PATH)/board/common/install-defaults.mk
include $(sort $(wildcard $(BR2_EXTERNAL_KEEL_PATH)/package/*/*.mk))
