#!/usr/bin/env python3
import argparse
import hashlib
import os

ROOT = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(ROOT)
XCODEPROJ = os.path.join(ROOT, "CarryOne.xcodeproj")
SCHEME_DIR = os.path.join(XCODEPROJ, "xcshareddata", "xcschemes")

HOST_SWIFT_FILES = [
    ("CarryOne", "CarryOneApp.swift"),
    ("CarryOne", "Models.swift"),
    ("CarryOne", "SharedOtpStore.swift"),
    ("CarryOne", "KeychainStore.swift"),
    ("CarryOne", "ProvisioningMonitor.swift"),
    ("CarryOne", "BackgroundKeepalive.swift"),
    ("CarryOne", "CallKitManager.swift"),
    ("CarryOne", "NotificationBridge.swift"),
    ("CarryOne", "FirebaseRTDBClient.swift"),
    ("CarryOne", "SyncStore.swift"),
    ("CarryOne", "Theme.swift"),
    ("CarryOne", "ContentView.swift"),
    ("CarryOne", "MessagesView.swift"),
    ("CarryOne", "NotificationsView.swift"),
    ("CarryOne", "CallsView.swift"),
    ("CarryOne", "StatusView.swift"),
]

KEYBOARD_SWIFT_FILES = [
    ("CarryOneKeyboard", "KeyboardViewController.swift"),
    ("CarryOne", "Models.swift"),
    ("CarryOne", "SharedOtpStore.swift"),
]

AUTOFILL_SWIFT_FILES = [
    ("CarryOneAutoFill", "CredentialProviderViewController.swift"),
    ("CarryOne", "SharedOtpStore.swift"),
]


def load_env_local():
    env_path = os.path.join(REPO_ROOT, ".env.local")
    if not os.path.isfile(env_path):
        return
    with open(env_path, "r", encoding="utf-8") as f:
        for raw_line in f:
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            k = k.strip()
            v = v.strip().strip('"').strip("'")
            if k and k not in os.environ:
                os.environ[k] = v


def uid(tag: str) -> str:
    return hashlib.sha256(tag.encode("utf-8")).hexdigest()[:24].upper()


def verify_inputs(include_autofill: bool):
    paths = [os.path.join(ROOT, folder, fname) for folder, fname in HOST_SWIFT_FILES]
    paths += [
        os.path.join(ROOT, "CarryOne", "Info.plist"),
        os.path.join(ROOT, "CarryOne", "CarryOne.entitlements"),
        os.path.join(ROOT, "CarryOne", "Assets.xcassets"),
        os.path.join(ROOT, "CarryOneKeyboard", "KeyboardViewController.swift"),
        os.path.join(ROOT, "CarryOneKeyboard", "Info.plist"),
        os.path.join(ROOT, "CarryOneKeyboard", "CarryOneKeyboard.entitlements"),
    ]
    if include_autofill:
        paths += [
            os.path.join(ROOT, "CarryOneAutoFill", "CredentialProviderViewController.swift"),
            os.path.join(ROOT, "CarryOneAutoFill", "Info.plist"),
            os.path.join(ROOT, "CarryOneAutoFill", "CarryOneAutoFill.entitlements"),
        ]
    for p in paths:
        if not os.path.exists(p):
            raise FileNotFoundError(p)


def build_pbxproj(include_autofill: bool, team_id: str, bundle_id: str) -> str:
    shared_group = f"{bundle_id}.shared"
    proj_id = uid("PBXProject")
    host_target_id = uid("PBXNativeTarget:CarryOne")
    kb_target_id = uid("PBXNativeTarget:CarryOneKeyboard")
    af_target_id = uid("PBXNativeTarget:CarryOneAutoFill")

    app_prod_id = uid("PBXFileReference:CarryOne.app")
    kb_prod_id = uid("PBXFileReference:CarryOneKeyboard.appex")
    af_prod_id = uid("PBXFileReference:CarryOneAutoFill.appex")

    main_grp_id = uid("PBXGroup:Main")
    host_grp_id = uid("PBXGroup:CarryOne")
    kb_grp_id = uid("PBXGroup:CarryOneKeyboard")
    af_grp_id = uid("PBXGroup:CarryOneAutoFill")
    prod_grp_id = uid("PBXGroup:Products")

    host_src_phase = uid("PBXSourcesBuildPhase:Host")
    host_fw_phase = uid("PBXFrameworksBuildPhase:Host")
    host_res_phase = uid("PBXResourcesBuildPhase:Host")
    embed_phase_id = uid("PBXCopyFilesBuildPhase:EmbedExtensions")

    kb_src_phase = uid("PBXSourcesBuildPhase:Keyboard")
    kb_fw_phase = uid("PBXFrameworksBuildPhase:Keyboard")
    kb_res_phase = uid("PBXResourcesBuildPhase:Keyboard")

    af_src_phase = uid("PBXSourcesBuildPhase:AutoFill")
    af_fw_phase = uid("PBXFrameworksBuildPhase:AutoFill")
    af_res_phase = uid("PBXResourcesBuildPhase:AutoFill")

    proj_cfg_list = uid("XCConfigurationList:Project")
    host_cfg_list = uid("XCConfigurationList:Host")
    kb_cfg_list = uid("XCConfigurationList:Keyboard")
    af_cfg_list = uid("XCConfigurationList:AutoFill")

    proj_dbg = uid("XCBuildConfiguration:Project:Debug")
    proj_rel = uid("XCBuildConfiguration:Project:Release")
    host_dbg = uid("XCBuildConfiguration:Host:Debug")
    host_rel = uid("XCBuildConfiguration:Host:Release")
    kb_dbg = uid("XCBuildConfiguration:Keyboard:Debug")
    kb_rel = uid("XCBuildConfiguration:Keyboard:Release")
    af_dbg = uid("XCBuildConfiguration:AutoFill:Debug")
    af_rel = uid("XCBuildConfiguration:AutoFill:Release")

    build_files = []
    file_refs = {}

    def ensure_ref(folder: str, fname: str, file_type: str) -> str:
        key = f"{folder}/{fname}"
        if key in file_refs:
            return file_refs[key][0]
        rid = uid(f"PBXFileReference:{key}")
        file_refs[key] = (rid, folder, fname, file_type)
        return rid

    host_src_entries = []
    host_grp_children = []
    for folder, fname in HOST_SWIFT_FILES:
        rid = ensure_ref(folder, fname, "sourcecode.swift")
        bf = uid(f"PBXBuildFile:Host:{folder}/{fname}")
        build_files.append(f"\t\t{bf} /* {fname} in Sources */ = {{isa = PBXBuildFile; fileRef = {rid} /* {fname} */; }};")
        host_src_entries.append(f"\t\t\t\t{bf} /* {fname} in Sources */,")
        host_grp_children.append(f"\t\t\t\t{rid} /* {fname} */,")

    assets_ref = ensure_ref("CarryOne", "Assets.xcassets", "folder.assetcatalog")
    assets_bf = uid("PBXBuildFile:Host:Assets.xcassets")
    build_files.append(f"\t\t{assets_bf} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {assets_ref} /* Assets.xcassets */; }};")
    host_info_ref = ensure_ref("CarryOne", "Info.plist", "text.plist.xml")
    host_ent_ref = ensure_ref("CarryOne", "CarryOne.entitlements", "text.plist.entitlements")
    host_grp_children.extend([
        f"\t\t\t\t{assets_ref} /* Assets.xcassets */,",
        f"\t\t\t\t{host_info_ref} /* Info.plist */,",
        f"\t\t\t\t{host_ent_ref} /* CarryOne.entitlements */,",
    ])

    kb_src_entries = []
    kb_grp_children = []
    for folder, fname in KEYBOARD_SWIFT_FILES:
        rid = ensure_ref(folder, fname, "sourcecode.swift")
        bf = uid(f"PBXBuildFile:Keyboard:{folder}/{fname}")
        build_files.append(f"\t\t{bf} /* {fname} in Sources */ = {{isa = PBXBuildFile; fileRef = {rid} /* {fname} */; }};")
        kb_src_entries.append(f"\t\t\t\t{bf} /* {fname} in Sources */,")
        if folder == "CarryOneKeyboard":
            kb_grp_children.append(f"\t\t\t\t{rid} /* {fname} */,")

    kb_info_ref = ensure_ref("CarryOneKeyboard", "Info.plist", "text.plist.xml")
    kb_ent_ref = ensure_ref("CarryOneKeyboard", "CarryOneKeyboard.entitlements", "text.plist.entitlements")
    kb_grp_children.extend([
        f"\t\t\t\t{kb_info_ref} /* Info.plist */,",
        f"\t\t\t\t{kb_ent_ref} /* CarryOneKeyboard.entitlements */,",
    ])

    kb_embed_bf = uid("PBXBuildFile:Embed:CarryOneKeyboard.appex")
    build_files.append(
        f"\t\t{kb_embed_bf} /* CarryOneKeyboard.appex in Embed App Extensions */ = {{isa = PBXBuildFile; fileRef = {kb_prod_id} /* CarryOneKeyboard.appex */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};"
    )

    af_src_entries = []
    af_grp_children = []
    af_embed_bf = uid("PBXBuildFile:Embed:CarryOneAutoFill.appex")
    if include_autofill:
        for folder, fname in AUTOFILL_SWIFT_FILES:
            rid = ensure_ref(folder, fname, "sourcecode.swift")
            bf = uid(f"PBXBuildFile:AutoFill:{folder}/{fname}")
            build_files.append(f"\t\t{bf} /* {fname} in Sources */ = {{isa = PBXBuildFile; fileRef = {rid} /* {fname} */; }};")
            af_src_entries.append(f"\t\t\t\t{bf} /* {fname} in Sources */,")
            if folder == "CarryOneAutoFill":
                af_grp_children.append(f"\t\t\t\t{rid} /* {fname} */,")
        af_info_ref = ensure_ref("CarryOneAutoFill", "Info.plist", "text.plist.xml")
        af_ent_ref = ensure_ref("CarryOneAutoFill", "CarryOneAutoFill.entitlements", "text.plist.entitlements")
        af_grp_children.extend([
            f"\t\t\t\t{af_info_ref} /* Info.plist */,",
            f"\t\t\t\t{af_ent_ref} /* CarryOneAutoFill.entitlements */,",
        ])
        build_files.append(
            f"\t\t{af_embed_bf} /* CarryOneAutoFill.appex in Embed App Extensions */ = {{isa = PBXBuildFile; fileRef = {af_prod_id} /* CarryOneAutoFill.appex */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};"
        )

    file_ref_lines = []
    for rid, folder, fname, ftype in file_refs.values():
        file_ref_lines.append(
            f'\t\t{rid} /* {fname} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype}; path = {fname}; sourceTree = "<group>"; }};'
        )
    file_ref_lines.append(
        f'\t\t{app_prod_id} /* CarryOne.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = CarryOne.app; sourceTree = BUILT_PRODUCTS_DIR; }};'
    )
    file_ref_lines.append(
        f'\t\t{kb_prod_id} /* CarryOneKeyboard.appex */ = {{isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = CarryOneKeyboard.appex; sourceTree = BUILT_PRODUCTS_DIR; }};'
    )
    if include_autofill:
        file_ref_lines.append(
            f'\t\t{af_prod_id} /* CarryOneAutoFill.appex */ = {{isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = CarryOneAutoFill.appex; sourceTree = BUILT_PRODUCTS_DIR; }};'
        )

    kb_proxy_id = uid("PBXContainerItemProxy:Keyboard")
    kb_dep_id = uid("PBXTargetDependency:Keyboard")
    af_proxy_id = uid("PBXContainerItemProxy:AutoFill")
    af_dep_id = uid("PBXTargetDependency:AutoFill")

    main_children = [
        f"\t\t\t\t{host_grp_id} /* CarryOne */,",
        f"\t\t\t\t{kb_grp_id} /* CarryOneKeyboard */,",
    ]
    prod_children = [
        f"\t\t\t\t{app_prod_id} /* CarryOne.app */,",
        f"\t\t\t\t{kb_prod_id} /* CarryOneKeyboard.appex */,",
    ]
    embed_files = [
        f"\t\t\t\t{kb_embed_bf} /* CarryOneKeyboard.appex in Embed App Extensions */,",
    ]
    host_deps = [
        f"\t\t\t\t{kb_dep_id} /* PBXTargetDependency */,",
    ]
    targets_list = [
        f"\t\t\t\t{host_target_id} /* CarryOne */,",
        f"\t\t\t\t{kb_target_id} /* CarryOneKeyboard */,",
    ]
    target_attrs = [
        f"\t\t\t\t\t{host_target_id} = {{ CreatedOnToolsVersion = 15.0; }};",
        f"\t\t\t\t\t{kb_target_id} = {{ CreatedOnToolsVersion = 15.0; }};",
    ]

    if include_autofill:
        main_children.append(f"\t\t\t\t{af_grp_id} /* CarryOneAutoFill */,")
        prod_children.append(f"\t\t\t\t{af_prod_id} /* CarryOneAutoFill.appex */,")
        embed_files.append(f"\t\t\t\t{af_embed_bf} /* CarryOneAutoFill.appex in Embed App Extensions */,")
        host_deps.append(f"\t\t\t\t{af_dep_id} /* PBXTargetDependency */,")
        targets_list.append(f"\t\t\t\t{af_target_id} /* CarryOneAutoFill */,")
        target_attrs.append(f"\t\t\t\t\t{af_target_id} = {{ CreatedOnToolsVersion = 15.0; }};")

    def ext_configs(cfg_dbg: str, cfg_rel: str, ext_bundle_id: str, folder: str, ent_file: str):
        common = [
            '\t\t\t\tAPPLICATION_EXTENSION_API_ONLY = YES;',
            f'\t\t\t\tCARRYONE_SHARED_GROUP = "{shared_group}";',
            f'\t\t\t\tCODE_SIGN_ENTITLEMENTS = "{folder}/{ent_file}";',
            '\t\t\t\tCODE_SIGN_IDENTITY = "Apple Development";',
            '\t\t\t\tCODE_SIGN_STYLE = Automatic;',
            '\t\t\t\tCURRENT_PROJECT_VERSION = 1;',
            f'\t\t\t\tDEVELOPMENT_TEAM = {team_id};',
            '\t\t\t\tGENERATE_INFOPLIST_FILE = NO;',
            f'\t\t\t\tINFOPLIST_FILE = "{folder}/Info.plist";',
            '\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (\n\t\t\t\t\t"$(inherited)",\n\t\t\t\t\t"@executable_path/Frameworks",\n\t\t\t\t\t"@executable_path/../../Frameworks",\n\t\t\t\t);',
            '\t\t\t\tMARKETING_VERSION = 0.2.0;',
            f'\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {ext_bundle_id};',
            '\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";',
            '\t\t\t\tSKIP_INSTALL = YES;',
            '\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";',
            '\t\t\t\tSWIFT_EMIT_LOC_STRINGS = NO;',
            '\t\t\t\tSWIFT_VERSION = 5.0;',
            '\t\t\t\tTARGETED_DEVICE_FAMILY = "1";',
        ]
        return [
            f"\t\t{cfg_dbg} /* Debug */ = {{",
            "\t\t\tisa = XCBuildConfiguration;",
            "\t\t\tbuildSettings = {",
            *common,
            "\t\t\t};",
            "\t\t\tname = Debug;",
            "\t\t};",
            f"\t\t{cfg_rel} /* Release */ = {{",
            "\t\t\tisa = XCBuildConfiguration;",
            "\t\t\tbuildSettings = {",
            *common,
            "\t\t\t};",
            "\t\t\tname = Release;",
            "\t\t};",
        ]

    host_common = [
        '\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;',
        '\t\t\t\tASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor;',
        f'\t\t\t\tCARRYONE_SHARED_GROUP = "{shared_group}";',
        '\t\t\t\tCODE_SIGN_ENTITLEMENTS = "CarryOne/CarryOne.entitlements";',
        '\t\t\t\tCODE_SIGN_IDENTITY = "Apple Development";',
        '\t\t\t\tCODE_SIGN_STYLE = Automatic;',
        '\t\t\t\tCURRENT_PROJECT_VERSION = 1;',
        f'\t\t\t\tDEVELOPMENT_TEAM = {team_id};',
        '\t\t\t\tGENERATE_INFOPLIST_FILE = NO;',
        '\t\t\t\tINFOPLIST_FILE = CarryOne/Info.plist;',
        '\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (\n\t\t\t\t\t"$(inherited)",\n\t\t\t\t\t"@executable_path/Frameworks",\n\t\t\t\t);',
        '\t\t\t\tMARKETING_VERSION = 0.2.0;',
        f'\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {bundle_id};',
        '\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";',
        '\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";',
        '\t\t\t\tSWIFT_EMIT_LOC_STRINGS = NO;',
        '\t\t\t\tSWIFT_VERSION = 5.0;',
        '\t\t\t\tTARGETED_DEVICE_FAMILY = "1";',
    ]

    lines = [
        "// !$*UTF8*$!",
        "{",
        "\tarchiveVersion = 1;",
        "\tclasses = {};",
        "\tobjectVersion = 56;",
        "\tobjects = {",
        "",
        "/* Begin PBXBuildFile section */",
        *build_files,
        "/* End PBXBuildFile section */",
        "",
        "/* Begin PBXContainerItemProxy section */",
        f"\t\t{kb_proxy_id} /* PBXContainerItemProxy */ = {{",
        "\t\t\tisa = PBXContainerItemProxy;",
        f"\t\t\tcontainerPortal = {proj_id} /* Project object */;",
        "\t\t\tproxyType = 1;",
        f"\t\t\tremoteGlobalIDString = {kb_target_id};",
        "\t\t\tremoteInfo = CarryOneKeyboard;",
        "\t\t};",
    ]
    if include_autofill:
        lines.extend([
            f"\t\t{af_proxy_id} /* PBXContainerItemProxy */ = {{",
            "\t\t\tisa = PBXContainerItemProxy;",
            f"\t\t\tcontainerPortal = {proj_id} /* Project object */;",
            "\t\t\tproxyType = 1;",
            f"\t\t\tremoteGlobalIDString = {af_target_id};",
            "\t\t\tremoteInfo = CarryOneAutoFill;",
            "\t\t};",
        ])
    lines.extend([
        "/* End PBXContainerItemProxy section */",
        "",
        "/* Begin PBXCopyFilesBuildPhase section */",
        f'\t\t{embed_phase_id} /* Embed App Extensions */ = {{',
        "\t\t\tisa = PBXCopyFilesBuildPhase;",
        "\t\t\tbuildActionMask = 2147483647;",
        '\t\t\tdstPath = "";',
        "\t\t\tdstSubfolderSpec = 13;",
        "\t\t\tfiles = (",
        *embed_files,
        "\t\t\t);",
        '\t\t\tname = "Embed App Extensions";',
        "\t\t\trunOnlyForDeploymentPostprocessing = 0;",
        "\t\t};",
        "/* End PBXCopyFilesBuildPhase section */",
        "",
        "/* Begin PBXFileReference section */",
        *file_ref_lines,
        "/* End PBXFileReference section */",
        "",
        "/* Begin PBXFrameworksBuildPhase section */",
        f"\t\t{host_fw_phase} /* Frameworks */ = {{ isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};",
        f"\t\t{kb_fw_phase} /* Frameworks */ = {{ isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};",
    ])
    if include_autofill:
        lines.append(
            f"\t\t{af_fw_phase} /* Frameworks */ = {{ isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};"
        )
    lines.extend([
        "/* End PBXFrameworksBuildPhase section */",
        "",
        "/* Begin PBXGroup section */",
        f"\t\t{main_grp_id} = {{",
        "\t\t\tisa = PBXGroup;",
        "\t\t\tchildren = (",
        *main_children,
        f"\t\t\t\t{prod_grp_id} /* Products */,",
        "\t\t\t);",
        '\t\t\tsourceTree = "<group>";',
        "\t\t};",
        f"\t\t{host_grp_id} /* CarryOne */ = {{",
        "\t\t\tisa = PBXGroup;",
        "\t\t\tchildren = (",
        *host_grp_children,
        "\t\t\t);",
        "\t\t\tpath = CarryOne;",
        '\t\t\tsourceTree = "<group>";',
        "\t\t};",
        f"\t\t{kb_grp_id} /* CarryOneKeyboard */ = {{",
        "\t\t\tisa = PBXGroup;",
        "\t\t\tchildren = (",
        *kb_grp_children,
        "\t\t\t);",
        "\t\t\tpath = CarryOneKeyboard;",
        '\t\t\tsourceTree = "<group>";',
        "\t\t};",
    ])
    if include_autofill:
        lines.extend([
            f"\t\t{af_grp_id} /* CarryOneAutoFill */ = {{",
            "\t\t\tisa = PBXGroup;",
            "\t\t\tchildren = (",
            *af_grp_children,
            "\t\t\t);",
            "\t\t\tpath = CarryOneAutoFill;",
            '\t\t\tsourceTree = "<group>";',
            "\t\t};",
        ])
    lines.extend([
        f"\t\t{prod_grp_id} /* Products */ = {{",
        "\t\t\tisa = PBXGroup;",
        "\t\t\tchildren = (",
        *prod_children,
        "\t\t\t);",
        "\t\t\tname = Products;",
        '\t\t\tsourceTree = "<group>";',
        "\t\t};",
        "/* End PBXGroup section */",
        "",
        "/* Begin PBXNativeTarget section */",
        f"\t\t{host_target_id} /* CarryOne */ = {{",
        "\t\t\tisa = PBXNativeTarget;",
        f"\t\t\tbuildConfigurationList = {host_cfg_list};",
        "\t\t\tbuildPhases = (",
        f"\t\t\t\t{host_src_phase} /* Sources */,",
        f"\t\t\t\t{host_fw_phase} /* Frameworks */,",
        f"\t\t\t\t{host_res_phase} /* Resources */,",
        f"\t\t\t\t{embed_phase_id} /* Embed App Extensions */,",
        "\t\t\t);",
        "\t\t\tbuildRules = ();",
        "\t\t\tdependencies = (",
        *host_deps,
        "\t\t\t);",
        "\t\t\tname = CarryOne;",
        "\t\t\tproductName = CarryOne;",
        f"\t\t\tproductReference = {app_prod_id} /* CarryOne.app */;",
        '\t\t\tproductType = "com.apple.product-type.application";',
        "\t\t};",
        f"\t\t{kb_target_id} /* CarryOneKeyboard */ = {{",
        "\t\t\tisa = PBXNativeTarget;",
        f"\t\t\tbuildConfigurationList = {kb_cfg_list};",
        "\t\t\tbuildPhases = (",
        f"\t\t\t\t{kb_src_phase} /* Sources */,",
        f"\t\t\t\t{kb_fw_phase} /* Frameworks */,",
        f"\t\t\t\t{kb_res_phase} /* Resources */,",
        "\t\t\t);",
        "\t\t\tbuildRules = ();",
        "\t\t\tdependencies = ();",
        "\t\t\tname = CarryOneKeyboard;",
        "\t\t\tproductName = CarryOneKeyboard;",
        f"\t\t\tproductReference = {kb_prod_id} /* CarryOneKeyboard.appex */;",
        '\t\t\tproductType = "com.apple.product-type.app-extension";',
        "\t\t};",
    ])
    if include_autofill:
        lines.extend([
            f"\t\t{af_target_id} /* CarryOneAutoFill */ = {{",
            "\t\t\tisa = PBXNativeTarget;",
            f"\t\t\tbuildConfigurationList = {af_cfg_list};",
            "\t\t\tbuildPhases = (",
            f"\t\t\t\t{af_src_phase} /* Sources */,",
            f"\t\t\t\t{af_fw_phase} /* Frameworks */,",
            f"\t\t\t\t{af_res_phase} /* Resources */,",
            "\t\t\t);",
            "\t\t\tbuildRules = ();",
            "\t\t\tdependencies = ();",
            "\t\t\tname = CarryOneAutoFill;",
            "\t\t\tproductName = CarryOneAutoFill;",
            f"\t\t\tproductReference = {af_prod_id} /* CarryOneAutoFill.appex */;",
            '\t\t\tproductType = "com.apple.product-type.app-extension";',
            "\t\t};",
        ])
    lines.extend([
        "/* End PBXNativeTarget section */",
        "",
        "/* Begin PBXProject section */",
        f"\t\t{proj_id} /* Project object */ = {{",
        "\t\t\tisa = PBXProject;",
        "\t\t\tattributes = {",
        "\t\t\t\tBuildIndependentTargetsInParallel = 1;",
        "\t\t\t\tLastSwiftUpdateCheck = 1500;",
        "\t\t\t\tLastUpgradeCheck = 1500;",
        "\t\t\t\tTargetAttributes = {",
        *target_attrs,
        "\t\t\t\t};",
        "\t\t\t};",
        f"\t\t\tbuildConfigurationList = {proj_cfg_list};",
        '\t\t\tcompatibilityVersion = "Xcode 14.0";',
        "\t\t\tdevelopmentRegion = en;",
        "\t\t\thasScannedForEncodings = 0;",
        "\t\t\tknownRegions = ( en, Base );",
        f"\t\t\tmainGroup = {main_grp_id};",
        f"\t\t\tproductRefGroup = {prod_grp_id} /* Products */;",
        '\t\t\tprojectDirPath = "";',
        '\t\t\tprojectRoot = "";',
        "\t\t\ttargets = (",
        *targets_list,
        "\t\t\t);",
        "\t\t};",
        "/* End PBXProject section */",
        "",
        "/* Begin PBXResourcesBuildPhase section */",
        f"\t\t{host_res_phase} /* Resources */ = {{ isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ( {assets_bf} /* Assets.xcassets in Resources */, ); runOnlyForDeploymentPostprocessing = 0; }};",
        f"\t\t{kb_res_phase} /* Resources */ = {{ isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};",
    ])
    if include_autofill:
        lines.append(
            f"\t\t{af_res_phase} /* Resources */ = {{ isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};"
        )
    lines.extend([
        "/* End PBXResourcesBuildPhase section */",
        "",
        "/* Begin PBXSourcesBuildPhase section */",
        f"\t\t{host_src_phase} /* Sources */ = {{",
        "\t\t\tisa = PBXSourcesBuildPhase;",
        "\t\t\tbuildActionMask = 2147483647;",
        "\t\t\tfiles = (",
        *host_src_entries,
        "\t\t\t);",
        "\t\t\trunOnlyForDeploymentPostprocessing = 0;",
        "\t\t};",
        f"\t\t{kb_src_phase} /* Sources */ = {{",
        "\t\t\tisa = PBXSourcesBuildPhase;",
        "\t\t\tbuildActionMask = 2147483647;",
        "\t\t\tfiles = (",
        *kb_src_entries,
        "\t\t\t);",
        "\t\t\trunOnlyForDeploymentPostprocessing = 0;",
        "\t\t};",
    ])
    if include_autofill:
        lines.extend([
            f"\t\t{af_src_phase} /* Sources */ = {{",
            "\t\t\tisa = PBXSourcesBuildPhase;",
            "\t\t\tbuildActionMask = 2147483647;",
            "\t\t\tfiles = (",
            *af_src_entries,
            "\t\t\t);",
            "\t\t\trunOnlyForDeploymentPostprocessing = 0;",
            "\t\t};",
        ])
    lines.extend([
        "/* End PBXSourcesBuildPhase section */",
        "",
        "/* Begin PBXTargetDependency section */",
        f"\t\t{kb_dep_id} /* PBXTargetDependency */ = {{",
        "\t\t\tisa = PBXTargetDependency;",
        f"\t\t\ttarget = {kb_target_id} /* CarryOneKeyboard */;",
        f"\t\t\ttargetProxy = {kb_proxy_id} /* PBXContainerItemProxy */;",
        "\t\t};",
    ])
    if include_autofill:
        lines.extend([
            f"\t\t{af_dep_id} /* PBXTargetDependency */ = {{",
            "\t\t\tisa = PBXTargetDependency;",
            f"\t\t\ttarget = {af_target_id} /* CarryOneAutoFill */;",
            f"\t\t\ttargetProxy = {af_proxy_id} /* PBXContainerItemProxy */;",
            "\t\t};",
        ])
    lines.extend([
        "/* End PBXTargetDependency section */",
        "",
        "/* Begin XCBuildConfiguration section */",
        f"\t\t{proj_dbg} /* Debug */ = {{",
        "\t\t\tisa = XCBuildConfiguration;",
        "\t\t\tbuildSettings = {",
        "\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;",
        "\t\t\t\tCLANG_ENABLE_MODULES = YES;",
        "\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;",
        "\t\t\t\tCOPY_PHASE_STRIP = NO;",
        "\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;",
        "\t\t\t\tENABLE_STRICT_OBJC_MSGSEND = YES;",
        "\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;",
        "\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;",
        "\t\t\t\tMTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;",
        "\t\t\t\tONLY_ACTIVE_ARCH = YES;",
        "\t\t\t\tSDKROOT = iphoneos;",
        "\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;",
        '\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";',
        "\t\t\t};",
        "\t\t\tname = Debug;",
        "\t\t};",
        f"\t\t{proj_rel} /* Release */ = {{",
        "\t\t\tisa = XCBuildConfiguration;",
        "\t\t\tbuildSettings = {",
        "\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;",
        "\t\t\t\tCLANG_ENABLE_MODULES = YES;",
        "\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;",
        "\t\t\t\tCOPY_PHASE_STRIP = NO;",
        '\t\t\t\tDEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";',
        "\t\t\t\tENABLE_NS_ASSERTIONS = NO;",
        "\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;",
        "\t\t\t\tSDKROOT = iphoneos;",
        "\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;",
        "\t\t\t\tVALIDATE_PRODUCT = YES;",
        "\t\t\t};",
        "\t\t\tname = Release;",
        "\t\t};",
        f"\t\t{host_dbg} /* Debug */ = {{",
        "\t\t\tisa = XCBuildConfiguration;",
        "\t\t\tbuildSettings = {",
        *host_common,
        "\t\t\t};",
        "\t\t\tname = Debug;",
        "\t\t};",
        f"\t\t{host_rel} /* Release */ = {{",
        "\t\t\tisa = XCBuildConfiguration;",
        "\t\t\tbuildSettings = {",
        *host_common,
        "\t\t\t};",
        "\t\t\tname = Release;",
        "\t\t};",
        *ext_configs(kb_dbg, kb_rel, f"{bundle_id}.keyboard", "CarryOneKeyboard", "CarryOneKeyboard.entitlements"),
    ])
    if include_autofill:
        lines.extend(
            ext_configs(af_dbg, af_rel, f"{bundle_id}.autofill", "CarryOneAutoFill", "CarryOneAutoFill.entitlements")
        )
    lines.extend([
        "/* End XCBuildConfiguration section */",
        "",
        "/* Begin XCConfigurationList section */",
        f"\t\t{proj_cfg_list} = {{ isa = XCConfigurationList; buildConfigurations = ( {proj_dbg}, {proj_rel}, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};",
        f"\t\t{host_cfg_list} = {{ isa = XCConfigurationList; buildConfigurations = ( {host_dbg}, {host_rel}, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};",
        f"\t\t{kb_cfg_list} = {{ isa = XCConfigurationList; buildConfigurations = ( {kb_dbg}, {kb_rel}, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};",
    ])
    if include_autofill:
        lines.append(
            f"\t\t{af_cfg_list} = {{ isa = XCConfigurationList; buildConfigurations = ( {af_dbg}, {af_rel}, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};"
        )
    lines.extend([
        "/* End XCConfigurationList section */",
        "",
        "\t};",
        f"\trootObject = {proj_id} /* Project object */;",
        "}",
        "",
    ])
    return "\n".join(lines)


def build_scheme(target_id: str) -> str:
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1500"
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
               BlueprintIdentifier = "{target_id}"
               BuildableName = "CarryOne.app"
               BlueprintName = "CarryOne"
               ReferencedContainer = "container:CarryOne.xcodeproj">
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
            BlueprintIdentifier = "{target_id}"
            BuildableName = "CarryOne.app"
            BlueprintName = "CarryOne"
            ReferencedContainer = "container:CarryOne.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""


def main():
    load_env_local()
    parser = argparse.ArgumentParser()
    parser.add_argument("--with-autofill", action="store_true")
    parser.add_argument("--team-id", default=os.environ.get("APPLE_TEAM_ID", ""))
    parser.add_argument("--bundle-id", default=os.environ.get("IOS_BUNDLE_ID", "app.carryone.ios"))
    args = parser.parse_args()

    team_id = args.team_id.strip()
    if not team_id or team_id == "YOUR_APPLE_TEAM_ID":
        raise SystemExit("Missing APPLE_TEAM_ID. Set it in .env.local or pass --team-id YOUR_APPLE_TEAM_ID.")

    bundle_id = args.bundle_id.strip()
    verify_inputs(args.with_autofill)
    os.makedirs(SCHEME_DIR, exist_ok=True)
    pbxproj_path = os.path.join(XCODEPROJ, "project.pbxproj")
    with open(pbxproj_path, "w", encoding="utf-8") as f:
        f.write(build_pbxproj(args.with_autofill, team_id, bundle_id))
    scheme_path = os.path.join(SCHEME_DIR, "CarryOne.xcscheme")
    with open(scheme_path, "w", encoding="utf-8") as f:
        f.write(build_scheme(uid("PBXNativeTarget:CarryOne")))
    print(f"Generated {pbxproj_path} (bundle={bundle_id}, with_autofill={args.with_autofill})")


if __name__ == "__main__":
    main()
