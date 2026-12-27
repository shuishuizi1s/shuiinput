#!/usr/bin/env python3
"""
Deterministic Xcode project generator for ShuiShuiInput (睡睡输入法).
Generates ShuiShuiInput.xcodeproj with:
  - ShuiShuiInputApp (iOS 17+ SwiftUI host app + RimeData folder ref + embedded keyboard extension)
  - ShuiShuiKeyboard (iOS 17+ UIKit keyboard extension)
  - Local SPM packages: Packages/ShuiShuiLogic and Packages/ShuiShuiKit
"""

import hashlib
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJ_DIR = ROOT / "ShuiShuiInput.xcodeproj"
SCHEME_DIR = PROJ_DIR / "xcshareddata" / "xcschemes"


def uid(seed: str) -> str:
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


def generate_pbxproj() -> str:
    # Deterministic IDs
    ids = {k: uid(f"shuishui.{k}") for k in [
        "project", "mainGroup", "productsGroup", "appGroup", "extGroup", "resGroup", "pkgGroup",
        "appProduct", "extProduct",
        "appTarget", "extTarget",
        "appSourcesPhase", "appFrameworksPhase", "appResourcesPhase", "appEmbedExtPhase",
        "extSourcesPhase", "extFrameworksPhase", "extResourcesPhase",
        "projConfigList", "projDebug", "projRelease",
        "appConfigList", "appDebug", "appRelease",
        "extConfigList", "extDebug", "extRelease",
        "targetDep", "containerProxy", "embedExtBuildFile",
        # Files
        "fAppMain", "fContentView", "fSettingsView", "fAppAssets", "fAppPlist", "fAppEnt",
        "fExtVC", "fExtPlist", "fExtEnt",
        "fRimeData",
        # Build files
        "bfAppMain", "bfContentView", "bfSettingsView", "bfAppAssets", "bfRimeData",
        "bfExtVC",
        # Local Swift Packages
        "pkgLogicRef", "pkgKitRef",
        "prodLogicApp", "prodRimeApp",
        "prodLogicExt", "prodRimeExt", "prodUIExt",
        "bfLogicApp", "bfRimeApp",
        "bfLogicExt", "bfRimeExt", "bfUIExt",
    ]}

    return f'''// !$*UTF8*$!
{{
	archiveVersion = 1;
	classes = {{
	}};
	objectVersion = 56;
	objects = {{

/* Begin PBXBuildFile section */
		{ids["bfAppMain"]} /* ShuiShuiInputApp.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ids["fAppMain"]} /* ShuiShuiInputApp.swift */; }};
		{ids["bfContentView"]} /* ContentView.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ids["fContentView"]} /* ContentView.swift */; }};
		{ids["bfSettingsView"]} /* SettingsView.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ids["fSettingsView"]} /* SettingsView.swift */; }};
		{ids["bfRimeData"]} /* RimeData in Resources */ = {{isa = PBXBuildFile; fileRef = {ids["fRimeData"]} /* RimeData */; }};
		{ids["bfAppAssets"]} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {ids["fAppAssets"]} /* Assets.xcassets */; }};
		{ids["bfExtVC"]} /* KeyboardViewController.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ids["fExtVC"]} /* KeyboardViewController.swift */; }};
		{ids["embedExtBuildFile"]} /* ShuiShuiKeyboard.appex in Embed Foundation Extensions */ = {{isa = PBXBuildFile; fileRef = {ids["extProduct"]} /* ShuiShuiKeyboard.appex */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};
		{ids["bfLogicApp"]} /* ShuiShuiLogic in Frameworks */ = {{isa = PBXBuildFile; productRef = {ids["prodLogicApp"]} /* ShuiShuiLogic */; }};
		{ids["bfRimeApp"]} /* ShuiShuiRimeEngine in Frameworks */ = {{isa = PBXBuildFile; productRef = {ids["prodRimeApp"]} /* ShuiShuiRimeEngine */; }};
		{ids["bfLogicExt"]} /* ShuiShuiLogic in Frameworks */ = {{isa = PBXBuildFile; productRef = {ids["prodLogicExt"]} /* ShuiShuiLogic */; }};
		{ids["bfRimeExt"]} /* ShuiShuiRimeEngine in Frameworks */ = {{isa = PBXBuildFile; productRef = {ids["prodRimeExt"]} /* ShuiShuiRimeEngine */; }};
		{ids["bfUIExt"]} /* ShuiShuiKeyboardUI in Frameworks */ = {{isa = PBXBuildFile; productRef = {ids["prodUIExt"]} /* ShuiShuiKeyboardUI */; }};
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
		{ids["containerProxy"]} /* PBXContainerItemProxy */ = {{
			isa = PBXContainerItemProxy;
			containerPortal = {ids["project"]} /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = {ids["extTarget"]};
			remoteInfo = ShuiShuiKeyboard;
		}};
/* End PBXContainerItemProxy section */

/* Begin PBXCopyFilesBuildPhase section */
		{ids["appEmbedExtPhase"]} /* Embed Foundation Extensions */ = {{
			isa = PBXCopyFilesBuildPhase;
			buildActionMask = 2147483647;
			dstPath = "";
			dstSubfolderSpec = 13;
			files = (
				{ids["embedExtBuildFile"]} /* ShuiShuiKeyboard.appex in Embed Foundation Extensions */,
			);
			name = "Embed Foundation Extensions";
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXCopyFilesBuildPhase section */

/* Begin PBXFileReference section */
		{ids["appProduct"]} /* ShuiShuiInputApp.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = ShuiShuiInputApp.app; sourceTree = BUILT_PRODUCTS_DIR; }};
		{ids["extProduct"]} /* ShuiShuiKeyboard.appex */ = {{isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = ShuiShuiKeyboard.appex; sourceTree = BUILT_PRODUCTS_DIR; }};
		{ids["fAppMain"]} /* ShuiShuiInputApp.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = ShuiShuiInputApp.swift; sourceTree = "<group>"; }};
		{ids["fContentView"]} /* ContentView.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = ContentView.swift; sourceTree = "<group>"; }};
		{ids["fSettingsView"]} /* SettingsView.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SettingsView.swift; sourceTree = "<group>"; }};
		{ids["fAppAssets"]} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = "<group>"; }};
		{ids["fAppPlist"]} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>"; }};
		{ids["fAppEnt"]} /* ShuiShuiInputApp.entitlements */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = ShuiShuiInputApp.entitlements; sourceTree = "<group>"; }};
		{ids["fExtVC"]} /* KeyboardViewController.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KeyboardViewController.swift; sourceTree = "<group>"; }};
		{ids["fExtPlist"]} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>"; }};
		{ids["fExtEnt"]} /* ShuiShuiKeyboard.entitlements */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = ShuiShuiKeyboard.entitlements; sourceTree = "<group>"; }};
		{ids["fRimeData"]} /* RimeData */ = {{isa = PBXFileReference; lastKnownFileType = folder; path = RimeData; sourceTree = "<group>"; }};
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
		{ids["appFrameworksPhase"]} /* Frameworks */ = {{
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{ids["bfLogicApp"]} /* ShuiShuiLogic in Frameworks */,
				{ids["bfRimeApp"]} /* ShuiShuiRimeEngine in Frameworks */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
		{ids["extFrameworksPhase"]} /* Frameworks */ = {{
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{ids["bfLogicExt"]} /* ShuiShuiLogic in Frameworks */,
				{ids["bfRimeExt"]} /* ShuiShuiRimeEngine in Frameworks */,
				{ids["bfUIExt"]} /* ShuiShuiKeyboardUI in Frameworks */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		{ids["mainGroup"]} = {{
			isa = PBXGroup;
			children = (
				{ids["appGroup"]} /* ShuiShuiInputApp */,
				{ids["extGroup"]} /* ShuiShuiKeyboard */,
				{ids["resGroup"]} /* Resources */,
				{ids["productsGroup"]} /* Products */,
			);
			sourceTree = "<group>";
		}};
		{ids["appGroup"]} /* ShuiShuiInputApp */ = {{
			isa = PBXGroup;
			children = (
				{ids["fAppMain"]} /* ShuiShuiInputApp.swift */,
				{ids["fContentView"]} /* ContentView.swift */,
				{ids["fSettingsView"]} /* SettingsView.swift */,
				{ids["fAppAssets"]} /* Assets.xcassets */,
				{ids["fAppPlist"]} /* Info.plist */,
				{ids["fAppEnt"]} /* ShuiShuiInputApp.entitlements */,
			);
			path = ShuiShuiInputApp;
			sourceTree = "<group>";
		}};
		{ids["extGroup"]} /* ShuiShuiKeyboard */ = {{
			isa = PBXGroup;
			children = (
				{ids["fExtVC"]} /* KeyboardViewController.swift */,
				{ids["fExtPlist"]} /* Info.plist */,
				{ids["fExtEnt"]} /* ShuiShuiKeyboard.entitlements */,
			);
			path = ShuiShuiKeyboard;
			sourceTree = "<group>";
		}};
		{ids["resGroup"]} /* Resources */ = {{
			isa = PBXGroup;
			children = (
				{ids["fRimeData"]} /* RimeData */,
			);
			path = Resources;
			sourceTree = "<group>";
		}};
		{ids["productsGroup"]} /* Products */ = {{
			isa = PBXGroup;
			children = (
				{ids["appProduct"]} /* ShuiShuiInputApp.app */,
				{ids["extProduct"]} /* ShuiShuiKeyboard.appex */,
			);
			name = Products;
			sourceTree = "<group>";
		}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		{ids["appTarget"]} /* ShuiShuiInputApp */ = {{
			isa = PBXNativeTarget;
			buildConfigurationList = {ids["appConfigList"]} /* Build configuration list for PBXNativeTarget "ShuiShuiInputApp" */;
			buildPhases = (
				{ids["appSourcesPhase"]} /* Sources */,
				{ids["appFrameworksPhase"]} /* Frameworks */,
				{ids["appResourcesPhase"]} /* Resources */,
				{ids["appEmbedExtPhase"]} /* Embed Foundation Extensions */,
			);
			buildRules = (
			);
			dependencies = (
				{ids["targetDep"]} /* PBXTargetDependency */,
			);
			name = ShuiShuiInputApp;
			packageProductDependencies = (
				{ids["prodLogicApp"]} /* ShuiShuiLogic */,
				{ids["prodRimeApp"]} /* ShuiShuiRimeEngine */,
			);
			productName = ShuiShuiInputApp;
			productReference = {ids["appProduct"]} /* ShuiShuiInputApp.app */;
			productType = "com.apple.product-type.application";
		}};
		{ids["extTarget"]} /* ShuiShuiKeyboard */ = {{
			isa = PBXNativeTarget;
			buildConfigurationList = {ids["extConfigList"]} /* Build configuration list for PBXNativeTarget "ShuiShuiKeyboard" */;
			buildPhases = (
				{ids["extSourcesPhase"]} /* Sources */,
				{ids["extFrameworksPhase"]} /* Frameworks */,
				{ids["extResourcesPhase"]} /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = ShuiShuiKeyboard;
			packageProductDependencies = (
				{ids["prodLogicExt"]} /* ShuiShuiLogic */,
				{ids["prodRimeExt"]} /* ShuiShuiRimeEngine */,
				{ids["prodUIExt"]} /* ShuiShuiKeyboardUI */,
			);
			productName = ShuiShuiKeyboard;
			productReference = {ids["extProduct"]} /* ShuiShuiKeyboard.appex */;
			productType = "com.apple.product-type.app-extension";
		}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		{ids["project"]} /* Project object */ = {{
			isa = PBXProject;
			attributes = {{
				BuildIndependentTargetsInParallel = 1;
				LastSwiftUpdateCheck = 1600;
				LastUpgradeCheck = 1600;
			}};
			buildConfigurationList = {ids["projConfigList"]} /* Build configuration list for PBXProject "ShuiShuiInput" */;
			compatibilityVersion = "Xcode 14.0";
			developmentRegion = zh_CN;
			hasScannedForEncodings = 0;
			knownRegions = (
				en,
				"zh-Hans",
				Base,
			);
			mainGroup = {ids["mainGroup"]};
			packageReferences = (
				{ids["pkgLogicRef"]} /* XCLocalSwiftPackageReference "Packages/ShuiShuiLogic" */,
				{ids["pkgKitRef"]} /* XCLocalSwiftPackageReference "Packages/ShuiShuiKit" */,
			);
			productRefGroup = {ids["productsGroup"]} /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				{ids["appTarget"]} /* ShuiShuiInputApp */,
				{ids["extTarget"]} /* ShuiShuiKeyboard */,
			);
		}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
		{ids["appResourcesPhase"]} /* Resources */ = {{
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{ids["bfRimeData"]} /* RimeData in Resources */,
				{ids["bfAppAssets"]} /* Assets.xcassets in Resources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
		{ids["extResourcesPhase"]} /* Resources */ = {{
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
		{ids["appSourcesPhase"]} /* Sources */ = {{
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{ids["bfAppMain"]} /* ShuiShuiInputApp.swift in Sources */,
				{ids["bfContentView"]} /* ContentView.swift in Sources */,
				{ids["bfSettingsView"]} /* SettingsView.swift in Sources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
		{ids["extSourcesPhase"]} /* Sources */ = {{
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{ids["bfExtVC"]} /* KeyboardViewController.swift in Sources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
		{ids["targetDep"]} /* PBXTargetDependency */ = {{
			isa = PBXTargetDependency;
			target = {ids["extTarget"]} /* ShuiShuiKeyboard */;
			targetProxy = {ids["containerProxy"]} /* PBXContainerItemProxy */;
		}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
		{ids["projDebug"]} /* Debug */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = dwarf;
				ENABLE_TESTABILITY = YES;
				GCC_OPTIMIZATION_LEVEL = 0;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				MTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;
				ONLY_ACTIVE_ARCH = YES;
				SDKROOT = iphoneos;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";
				SWIFT_OPTIMIZATION_LEVEL = "-Onone";
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = "1,2";
			}};
			name = Debug;
		}};
		{ids["projRelease"]} /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
				ENABLE_NS_ASSERTIONS = NO;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				SDKROOT = iphoneos;
				SWIFT_COMPILATION_MODE = wholemodule;
				SWIFT_OPTIMIZATION_LEVEL = "-O";
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = "1,2";
			}};
			name = Release;
		}};
		{ids["appDebug"]} /* Debug */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = ShuiShuiInputApp/ShuiShuiInputApp.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = ShuiShuiInputApp/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 1.0.0;
				OTHER_LDFLAGS = "-lc++";
				PRODUCT_BUNDLE_IDENTIFIER = com.shuishui.input;
				PRODUCT_NAME = "$(TARGET_NAME)";
			}};
			name = Debug;
		}};
		{ids["appRelease"]} /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = ShuiShuiInputApp/ShuiShuiInputApp.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = ShuiShuiInputApp/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 1.0.0;
				OTHER_LDFLAGS = "-lc++";
				PRODUCT_BUNDLE_IDENTIFIER = com.shuishui.input;
				PRODUCT_NAME = "$(TARGET_NAME)";
			}};
			name = Release;
		}};
		{ids["extDebug"]} /* Debug */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				APPLICATION_EXTENSION_API_ONLY = YES;
				CODE_SIGN_ENTITLEMENTS = ShuiShuiKeyboard/ShuiShuiKeyboard.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = ShuiShuiKeyboard/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 1.0.0;
				OTHER_LDFLAGS = "-lc++";
				PRODUCT_BUNDLE_IDENTIFIER = com.shuishui.input.keyboard;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
			}};
			name = Debug;
		}};
		{ids["extRelease"]} /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				APPLICATION_EXTENSION_API_ONLY = YES;
				CODE_SIGN_ENTITLEMENTS = ShuiShuiKeyboard/ShuiShuiKeyboard.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = ShuiShuiKeyboard/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 1.0.0;
				OTHER_LDFLAGS = "-lc++";
				PRODUCT_BUNDLE_IDENTIFIER = com.shuishui.input.keyboard;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
			}};
			name = Release;
		}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
		{ids["projConfigList"]} /* Build configuration list for PBXProject "ShuiShuiInput" */ = {{
			isa = XCConfigurationList;
			buildConfigurations = (
				{ids["projDebug"]} /* Debug */,
				{ids["projRelease"]} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		}};
		{ids["appConfigList"]} /* Build configuration list for PBXNativeTarget "ShuiShuiInputApp" */ = {{
			isa = XCConfigurationList;
			buildConfigurations = (
				{ids["appDebug"]} /* Debug */,
				{ids["appRelease"]} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		}};
		{ids["extConfigList"]} /* Build configuration list for PBXNativeTarget "ShuiShuiKeyboard" */ = {{
			isa = XCConfigurationList;
			buildConfigurations = (
				{ids["extDebug"]} /* Debug */,
				{ids["extRelease"]} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		}};
/* End XCConfigurationList section */

/* Begin XCLocalSwiftPackageReference section */
		{ids["pkgLogicRef"]} /* XCLocalSwiftPackageReference "Packages/ShuiShuiLogic" */ = {{
			isa = XCLocalSwiftPackageReference;
			relativePath = Packages/ShuiShuiLogic;
		}};
		{ids["pkgKitRef"]} /* XCLocalSwiftPackageReference "Packages/ShuiShuiKit" */ = {{
			isa = XCLocalSwiftPackageReference;
			relativePath = Packages/ShuiShuiKit;
		}};
/* End XCLocalSwiftPackageReference section */

/* Begin XCSwiftPackageProductDependency section */
		{ids["prodLogicApp"]} /* ShuiShuiLogic */ = {{
			isa = XCSwiftPackageProductDependency;
			package = {ids["pkgLogicRef"]} /* XCLocalSwiftPackageReference "Packages/ShuiShuiLogic" */;
			productName = ShuiShuiLogic;
		}};
		{ids["prodRimeApp"]} /* ShuiShuiRimeEngine */ = {{
			isa = XCSwiftPackageProductDependency;
			package = {ids["pkgKitRef"]} /* XCLocalSwiftPackageReference "Packages/ShuiShuiKit" */;
			productName = ShuiShuiRimeEngine;
		}};
		{ids["prodLogicExt"]} /* ShuiShuiLogic */ = {{
			isa = XCSwiftPackageProductDependency;
			package = {ids["pkgLogicRef"]} /* XCLocalSwiftPackageReference "Packages/ShuiShuiLogic" */;
			productName = ShuiShuiLogic;
		}};
		{ids["prodRimeExt"]} /* ShuiShuiRimeEngine */ = {{
			isa = XCSwiftPackageProductDependency;
			package = {ids["pkgKitRef"]} /* XCLocalSwiftPackageReference "Packages/ShuiShuiKit" */;
			productName = ShuiShuiRimeEngine;
		}};
		{ids["prodUIExt"]} /* ShuiShuiKeyboardUI */ = {{
			isa = XCSwiftPackageProductDependency;
			package = {ids["pkgKitRef"]} /* XCLocalSwiftPackageReference "Packages/ShuiShuiKit" */;
			productName = ShuiShuiKeyboardUI;
		}};
/* End XCSwiftPackageProductDependency section */
	}};
	rootObject = {ids["project"]} /* Project object */;
}}
'''


def generate_scheme(app_target_id: str) -> str:
    return f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{app_target_id}"
               BuildableName = "ShuiShuiInputApp.app"
               BlueprintName = "ShuiShuiInputApp"
               ReferencedContainer = "container:ShuiShuiInput.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{app_target_id}"
            BuildableName = "ShuiShuiInputApp.app"
            BlueprintName = "ShuiShuiInputApp"
            ReferencedContainer = "container:ShuiShuiInput.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
</Scheme>
'''


def main() -> None:
    PROJ_DIR.mkdir(parents=True, exist_ok=True)
    SCHEME_DIR.mkdir(parents=True, exist_ok=True)
    (PROJ_DIR / "project.pbxproj").write_text(generate_pbxproj(), encoding="utf-8")
    (SCHEME_DIR / "ShuiShuiInputApp.xcscheme").write_text(
        generate_scheme(uid("shuishui.appTarget")),
        encoding="utf-8",
    )
    print(f"Generated {PROJ_DIR}")


if __name__ == "__main__":
    main()
