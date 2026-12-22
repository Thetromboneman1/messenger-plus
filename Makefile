TARGET := iphone:clang:latest:15.1
# arm64 only. This targets iPhone 11 → latest, all sideloaded / re-signed: those
# apps run in the arm64 slice even on A12+ (arm64e) devices - the arm64e slice is
# reserved for Apple-signed platform binaries - so an injected arm64e slice would
# never load. Dropping it also removes the "incompatible arm64e ABI" linker warning.
ARCHS  := arm64
INSTALL_TARGET_PROCESSES = Messenger

# Set to 1 (or export in your environment) when building for a roothide
# jailbreak, which needs the .jbroot loader-path indirection.
THEOS_PACKAGE_SCHEME ?= rootless
THEOS ?= $(HOME)/theos

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = MessengerPlus

MessengerPlus_FILES = \
	src/Core/MSGPlus.m \
	src/Core/MSGPPrefs.m \
	src/Core/MSGPResources.m \
	src/Core/MSGPTrace.m \
	src/Core/MSGPEntry.xm \
	src/UI/Alert/MSGPAlert.m \
	src/UI/Toast/MSGPToastWindow.m \
	src/UI/Toast/MSGPToastView.m \
	src/UI/Toast/MSGPToastManager.m \
	src/UI/Sheet/MSGPSheetPresenter.m \
	src/UI/Sheet/MSGPSheetController.m \
	src/UI/Sheet/MSGPDetentPresentationController.m \
	src/Settings/MSGPSearchBar.m \
	src/Settings/MSGPSettingsController.m \
	src/Features/AppChrome/MSGPChromeHooks.xm \
	src/Features/AppIcons/MSGPAppIconController.m \
	src/Features/AppIcons/MSGPAppIconHooks.xm \
	src/Features/Cache/MSGPCacheCleaner.m \
	src/Features/Language/MSGPLanguageController.m \
	src/Features/Links/MSGPLinkHooks.xm \
	src/Features/Media/MSGPMediaHooks.xm \
	src/Features/FacebookPlus/MSGPFacebookPlusHooks.xm \
	src/Features/Notifications/MSGPNotificationDedup.m \
	src/Features/Notifications/MSGPNotificationHooks.xm \
	src/Features/Onboarding/MSGPWelcomeController.m \
	src/Features/Confirmation/MSGPConfirmHooks.xm \
	src/Features/Calls/MSGPInAppCallHooks.xm \
	src/Features/CallRecording/MSGPCallRecorder.m \
	src/Features/CallRecording/MSGPCallVideoWriter.m \
	src/Features/CallRecording/MSGPCallRecordingFiles.m \
	src/Features/CallRecording/MSGPCallRecordControl.m \
	src/Features/CallRecording/MSGPCallRecordingHooks.xm \
	src/Features/Fonts/MSGPFontManager.m \
	src/Features/Fonts/MSGPFontController.m \
	src/Features/Fonts/MSGPFontHooks.xm \
	src/Features/Inbox/MSGPInboxHooks.xm \
	src/Features/Instants/MSGPInstantHooks.xm \
	src/Features/Messages/MSGPMessageMemory.m \
	src/Features/Messages/MSGPEditHistoryController.m \
	src/Features/Messages/MSGPMessageHooks.xm \
	src/Features/Notifications/MSGPNotifyDiagnostics.mm \
	src/Features/Privacy/MSGPReadReceiptHooks.xm \
	src/Features/Privacy/MSGPScreenshotHooks.xm \
	src/Features/Stories/MSGPStoryHooks.xm \
	src/Features/TabBar/MSGPTabBarHooks.xm \
	src/Features/Update/MSGPUpdateChecker.m \
	src/Features/Update/MSGPUpdateController.m \
	src/Features/Universal/MSGPUniversalHooks.xm \
	src/PluginsInject/PluginsInject.mm \
	src/PluginsInject/Paths.mm \
	src/PluginsInject/SecRebinds.xm \
	src/PluginsInject/SideloadFix.xm \
	src/Core/fishhook/fishhook.c

# The tweak's own version, read from control, exposed to the code as MSGP_VERSION
# (an NSString literal) so nothing hardcodes it - the settings screen shows it,
# and an update checker can compare it against GitHub releases.
MSGP_VERSION := $(shell awk -F': ' '/^Version:/{print $$2; exit}' control)

# Every directory a source may #import a sibling header from. One list, used by
# the compiler below, by the .clangd the compile-commands target writes, and by
# scripts/doctor.py - so the editor and the typechecker cannot drift from the
# build the way they silently do when each keeps its own copy.
MSGP_INCLUDE_DIRS = \
	src/Core \
	src/UI \
	src/UI/Alert \
	src/UI/Toast \
	src/UI/Sheet \
	src/Settings \
	src/Features \
	src/Features/AppChrome \
	src/Features/AppIcons \
	src/Features/Cache \
	src/Features/CallRecording \
	src/Features/Calls \
	src/Features/Confirmation \
	src/Features/Fonts \
	src/Features/Language \
	src/Features/Links \
	src/Features/Media \
	src/Features/FacebookPlus \
	src/Features/Inbox \
	src/Features/Instants \
	src/Features/Messages \
	src/Features/Notifications \
	src/Features/Onboarding \
	src/Features/Privacy \
	src/Features/Stories \
	src/Features/TabBar \
	src/Features/Update \
	src/Features/Universal \
	src/PluginsInject

MessengerPlus_CFLAGS  = -fobjc-arc -Wno-deprecated-declarations \
	-DMSGP_VERSION='@"$(MSGP_VERSION)"' \
	$(addprefix -I,$(MSGP_INCLUDE_DIRS))
MessengerPlus_FRAMEWORKS = UIKit Foundation Photos PhotosUI QuartzCore CoreGraphics CoreText AVFoundation CoreMedia CoreVideo AudioToolbox Security WebKit UserNotifications QuickLook ImageIO

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += resources
include $(THEOS_MAKE_PATH)/aggregate.mk

# Editor support. Without a compilation database, clangd and the VS Code C/C++
# extension cannot find the iOS SDK and every Foundation type reads as
# "Unknown type name".
#
# We cannot let bear *intercept* the build: theos compiles with the Xcode
# toolchain's Apple-signed clang, and macOS strips DYLD_INSERT_LIBRARIES (bear's
# interception mechanism) from hardened-runtime Apple binaries, so `bear -- make`
# only ever records an empty "[]". Instead we use bear's `parse-sh`, which reads
# theos's own dry-run (`make -n`) and turns each compile into a database entry
# with the real flags - no interception, works on any macOS. theos wraps every
# compile in a `( … )` subshell that parse-sh would skip, so the sed first
# unwraps it to a bare command. Logos .xm files appear as their preprocessed
# .theos/obj/…/<name>.xm.mm; editing the original .xm is covered by .clangd above.
.PHONY: compile-commands
compile-commands:
	@command -v bear >/dev/null 2>&1 || { \
		echo "error: bear is not installed."; \
		echo "       Debian/Ubuntu: sudo apt install bear"; \
		echo "       macOS:         brew install bear"; \
		exit 1; \
	}
	@echo "==> Generating .clangd…"
	@sdk=$$(ls -d "$(THEOS)"/sdks/iPhoneOS*.sdk 2>/dev/null | sort -V | tail -1); \
	if [ -z "$$sdk" ]; then \
		echo "error: no iPhoneOS SDK found under $(THEOS)/sdks"; exit 1; \
	fi; \
	sdkver=$$(basename "$$sdk" .sdk | sed 's/^iPhoneOS//'); \
	{ \
		echo "CompileFlags:"; \
		echo "  Add:"; \
		echo "    - -target"; \
		echo "    - arm64-apple-ios$$sdkver"; \
		echo "    - -isysroot"; \
		echo "    - $$sdk"; \
		echo "    - -I$(THEOS)/include"; \
		echo "    - -I$(THEOS)/include/iphone"; \
		echo "    - -I$(THEOS)/vendor/include"; \
		echo "    - -I$(THEOS)/include/_fallback"; \
		echo "    - -F$$sdk/System/Library/Frameworks"; \
		echo "    - -F$$sdk/System/Library/PrivateFrameworks"; \
		echo "    - -F$(THEOS)/vendor/lib"; \
		for d in $(MSGP_INCLUDE_DIRS); do echo "    - -I$$(pwd)/$$d"; done; \
		echo "    - -DTARGET_IPHONE=1"; \
		echo "    - -DDEBUG"; \
		echo "    - -DMSGP_VERSION=@\"$(MSGP_VERSION)\""; \
		echo "    - -fobjc-arc"; \
		echo "    - -Wno-deprecated-declarations"; \
		echo "    - -ferror-limit=0"; \
		echo ""; \
		echo "Diagnostics:"; \
		echo "  Suppress:"; \
		echo "    - unknown_type_name"; \
		echo "    - undeclared_var_use"; \
		echo "    - undeclared_var_use_suggest"; \
		echo "    - duplicate_decl_context"; \
		echo "    - expected_unqualified_id"; \
		echo "    - err_expected_unqualified"; \
		echo "    - expected_either"; \
		echo "    - expected_expression"; \
		echo "    - missing_method_context"; \
		echo "    - invalid_token_after_toplevel_declarator"; \
		echo "    - fatal_too_many_errors"; \
	} > .clangd
	@echo "==> Recording compile commands with bear…"
	@$(MAKE) clean >/dev/null
	@$(MAKE) -n | sed -E 's/.*set -o pipefail; \(//; s/\)[[:space:]]*$$//' \
		| bear parse-sh -o compile_commands.json 2>/dev/null
	@echo "==> Wrote compile_commands.json and .clangd"

# Every check scripts/doctor.py has: every tracked source typechecked in the
# shipped configuration, the target actually linked, and the repository's own
# rules over whatever git tracks. This target runs all of them: a check that has
# to be requested separately tends not to be run at all.
.PHONY: check
check:
	@python3 scripts/doctor.py
