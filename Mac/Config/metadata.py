import plistlib, sys
from pathlib import Path

out = Path(sys.argv[1])
for ime in [True, False]:
    name = 'ShuiShuiMac' if ime else 'ShuiShuiClipboard'
    identifier = 'com.shuishui.inputmethod.Shuishui' if ime else 'com.shuishui.input.clipboard'
    title = '睡睡输入法' if ime else '睡睡剪贴板'
    p = dict(CFBundleName=title, CFBundleDisplayName=title, CFBundleExecutable=name,
             CFBundleIdentifier=identifier, CFBundlePackageType='APPL', LSUIElement=True,
             CFBundleIconFile='AppIcon', CFBundleVersion='6' if ime else '2', CFBundleShortVersionString='1.0.6' if ime else '1.0.5', LSMinimumSystemVersion='14.0',
             NSPrincipalClass='NSApplication', CFBundleDevelopmentRegion='zh-Hans')
    if ime:
        key = identifier + '.Hans'
        mode = dict(TISInputSourceID=key, TISIntendedLanguage='zh-Hans',
                    tsInputModeDefaultStateKey=True, tsInputModeIsVisibleKey=True,
                    tsInputModePrimaryInScriptKey=True, tsInputModeScriptKey='smUnicodeScript',
                    tsInputModeCharacterRepertoireKey=['Hans'], tsInputModeMenuIconFileKey='Shui.pdf',
                    tsInputModePaletteIconFileKey='Shui.pdf',tsInputModeAlternateMenuIconFileKey='Shui.pdf')
        p.update(InputMethodConnectionName='ShuiShuiMac_Connection',
                 InputMethodServerControllerClass='ShuiInputController',
                 InputMethodServerDelegateClass='ShuiInputController', TISInputSourceID=identifier,
                 ComponentInputModeDict=dict(tsInputModeListKey={key:mode},tsVisibleInputModeOrderedArrayKey=[key]))
    else:
        p.update(NSLocalNetworkUsageDescription='发现你配对的 iPhone，并加密同步剪贴板。',NSBonjourServices=['_shuisync._tcp'])
    folder=out/(name+'.app')/'Contents'
    (folder/'Info.plist').write_bytes(plistlib.dumps(p))
    if ime:
        for locale, label in [('zh-Hans','睡睡输入法'),('en','ShuiShui')]:
            d=folder/'Resources'/(locale+'.lproj')
            d.mkdir(exist_ok=True)
            (d/'InfoPlist.strings').write_text(f'"{key}" = "{label}";\n"CFBundleDisplayName" = "{label}";\n')
