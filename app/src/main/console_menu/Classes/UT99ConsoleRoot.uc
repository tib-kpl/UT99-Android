// Keep the original UT menu objects: game types, mods and campaign own their actions.
class UT99ConsoleRoot extends UMenuRootWindow;

var UT99ConsoleHome Home;
// Set once the player has been connected to a server (kept in the ini), so the
// "Reconnect" entry is only offered when there is a server to go back to.
var config bool bHasServerHistory;
var Texture Backdrop[12];
var UT99ConsoleMatch MatchScreen;
var UT99ConsoleLists ListsScreen;
var Texture MapBackdrop;
var string BackdropMapName;
var bool bLoggedGameplayMenu;
var UT99ConsoleCampaign CampaignScreen;
var UT99ConsoleSaves SavesScreen;
var bool bOpenHomeAfterTravel;
var UT99ConsoleDialog DialogScreen;
var float NavigationClock, NextBackTime;
var bool bIgnoreSyntheticHover;
var localized string NetworkErrorTitle;
var int ClientNetworkVersion;
var float BlankMenuTime;
var int BlankMenuRecoveries;

// Controller focus and touch hit testing do not require a pointer overlay.
function DrawMouse(Canvas C)
{
}

function SetSyntheticHover(bool bIgnore)
{
    bIgnoreSyntheticHover = bIgnore;
}

function bool IsGameplayMenu()
{
    local string MapURL;
    if(Console.bLocked || Console.bQuickKeyEnable) return False;
    MapURL = GetLevel().GetLocalURL();
    if(Left(MapURL, 5) ~= "Entry" || Left(MapURL, 9) ~= "CityIntro" ||
       Left(MapURL, 11) ~= "UT-Logo-Map" || Left(MapURL, 9) ~= "UTCredits")
        return False;
    if(GetLevel().Game != None && GetLevel().Game.IsA('UTIntro')) return False;
    return True;
}

function ResetHome()
{
    Home.Page = None;
    Home.Depth = 0;
    Home.Row = 0;
    Home.FirstRow = 0;
    Home.BuildList();
}

function LeaveGame()
{
    ResetHome();
    bOpenHomeAfterTravel = True;
    Console.bLocked = False;
    Console.CloseUWindow();
    GetPlayerOwner().ClientTravel("UT-Logo-Map.unr?Game=Botpack.UTIntro", TRAVEL_Absolute, False);
}

function NotifyAfterLevelChange()
{
    Super.NotifyAfterLevelChange();
    if(bOpenHomeAfterTravel && Left(GetLevel().GetLocalURL(), 11) ~= "UT-Logo-Map")
    {
        bOpenHomeAfterTravel = False;
        ResetHome();
        Console.bLocked = False;
        Console.bQuickKeyEnable = False;
        Console.LaunchUWindow();
        MenuBar.HideWindow();
        Home.ShowWindow(); Home.FocusWindow();
    }
}

function bool HandleCapturedControllerKey(int Key)
{
    if(DialogScreen == None || !DialogScreen.bWindowVisible || DialogScreen.BindingOwner == None || !DialogScreen.BindingOwner.bPolling) return False;
    DialogScreen.BindingOwner.KeyDown(Key, 0, 0);
    DialogScreen.RefreshExtraBindings();
    DialogScreen.BindingOwner = None;
    DialogScreen.FocusWindow(); DialogScreen.BuildList();
    return True;
}

// Shared debounce covers Android key and SDL joystick duplicates.
function bool HandleBackButton()
{
    if(!Console.bUWindowActive || Console.bQuickKeyEnable) return False;
    if(NavigationClock < NextBackTime) return True;
    NextBackTime = NavigationClock+0.20;
    if(DialogScreen != None && DialogScreen.bWindowVisible && DialogScreen.BindingOwner != None && DialogScreen.BindingOwner.bPolling)
    {
        DialogScreen.BindingOwner.KeyDown(0xC9, 0, 0);
        DialogScreen.BindingOwner = None;
        DialogScreen.BuildList();
    }
    else CloseActiveWindow();
    return True;
}

// Called by the native Start queue, separately from Escape / B navigation.
function bool HandleStartButton()
{
    local UWindowWindow W;
    local int i;
    if(!IsGameplayMenu()) return False;
    if(!Console.bUWindowActive)
    {
        ResetHome();
        MenuBar.CloseUp();
        return False;
    }
    GetPlayerOwner().ConsoleCommand("ANDROID_HIDE_KEYBOARD");
    while(DialogScreen != None && DialogScreen.bWindowVisible) DialogScreen.CloseForResume();
    if(ListsScreen != None && ListsScreen.bWindowVisible)
    {
        ListsScreen.NativeWindow.Close();
        ListsScreen.Close(True);
        MatchScreen.NativeWindow.Close();
        MatchScreen.Close(True);
    }
    else if(MatchScreen != None && MatchScreen.bWindowVisible)
    {
        MatchScreen.NativeWindow.Close();
        MatchScreen.Close(True);
    }
    // Closing a native confirmation may create a follow-up notification.
    for(i = 0; i < 16; i++)
    {
        for(W = LastChildWindow; W != None; W = W.PrevSiblingWindow)
            if(UWindowFramedWindow(W) != None && W.bWindowVisible) break;
        if(W == None) break;
        W.Close();
    }
    ResetHome();
    MenuBar.CloseUp();
    Console.CloseUWindow();
    bLoggedGameplayMenu = False;
    return True;
}

function ChooseMapBackdrop()
{
    local string FirstMap, NextMap, MapNames[256], ObjectName;
    local int Total, i, Pick;
    FirstMap = GetPlayerOwner().GetMapName("", "", 0);
    NextMap = FirstMap;
    while(NextMap != "" && Total < 256)
    {
        if(Left(NextMap, 3) ~= "DM-" || Left(NextMap, 4) ~= "CTF-" ||
           Left(NextMap, 4) ~= "DOM-" || Left(NextMap, 3) ~= "AS-")
            MapNames[Total++] = NextMap;
        NextMap = GetPlayerOwner().GetMapName("", NextMap, 1);
        if(NextMap ~= FirstMap) break;
    }
    for(i = 0; i < Min(Total, 8); i++)
    {
        Pick = Rand(Total);
        BackdropMapName = Left(MapNames[Pick], Len(MapNames[Pick])-4);
        ObjectName = BackdropMapName$".Screenshot";
        MapBackdrop = Texture(DynamicLoadObject(ObjectName, class'Texture', True));
        if(MapBackdrop != None) return;
    }
    BackdropMapName = "";
}

function Created()
{
    local UMenuMultiplayerMenu M;
    Super.Created();
    ClientNetworkVersion = int(GetPlayerOwner().ConsoleCommand("ANDROID_CLIENT_NET_VERSION"));
    if(ClientNetworkVersion == 0) ClientNetworkVersion = int(GetEntryLevel().EngineVersion);
    ChooseMapBackdrop();
    MenuBar.bShowMenu = False;
    MenuBar.CloseUp();
    MenuBar.HideWindow();
    M = UMenuMultiplayerMenu(MenuBar.Multiplayer);
    if(M != None)
    {
        if(M.LAN == None) M.LAN = M.AddMenuItem("LAN", None);
        if(M.Browser == None) M.Browser = M.AddMenuItem("Internet", None);
    }
    Home = UT99ConsoleHome(CreateWindow(class'UT99ConsoleHome', 0, 0, WinWidth, WinHeight));
    Home.FocusWindow();
}

function Resized()
{
    Super.Resized();
    if(Home != None)
        Home.SetSize(WinWidth, WinHeight);
    if(MatchScreen != None)
        MatchScreen.SetSize(WinWidth, WinHeight);
    if(ListsScreen != None)
        ListsScreen.SetSize(WinWidth, WinHeight);
    if(CampaignScreen != None)
        CampaignScreen.SetSize(WinWidth, WinHeight);
    if(SavesScreen != None)
        SavesScreen.SetSize(WinWidth, WinHeight);
    if(DialogScreen != None)
        DialogScreen.SetSize(WinWidth, WinHeight);
}

function bool ConsoleScreenVisible()
{
    return Home.bWindowVisible || (MatchScreen != None && MatchScreen.bWindowVisible) ||
        (ListsScreen != None && ListsScreen.bWindowVisible) ||
        (CampaignScreen != None && CampaignScreen.bWindowVisible) ||
        (SavesScreen != None && SavesScreen.bWindowVisible) ||
        (DialogScreen != None && DialogScreen.bWindowVisible);
}

// A locked campaign transition could leave only the backdrop on screen with
// no screen to drive. Log the visible root windows (UWindow unlinks hidden
// ones), then bring the campaign screen back or fall back to the home menu.
function CheckBlankMenu(float Delta)
{
    local UWindowWindow W, Next;
    if(!Console.bLocked || !Console.bUWindowActive || Console.bQuickKeyEnable || ConsoleScreenVisible())
    {
        BlankMenuTime = 0;
        if(!Console.bLocked) BlankMenuRecoveries = 0;
        return;
    }
    BlankMenuTime += Delta;
    if(BlankMenuTime < 3) return;
    BlankMenuTime = 0;
    Log("UT99Console blank menu: recoveries="@BlankMenuRecoveries@"campaign="@CampaignScreen);
    for(W = FirstChildWindow; W != None; W = W.NextSiblingWindow)
        Log("UT99Console blank menu visible child="@W@"owner="@W.OwnerWindow);
    if(CampaignScreen != None && !CampaignScreen.bFinished && BlankMenuRecoveries == 0)
    {
        BlankMenuRecoveries++;
        CampaignScreen.ShowWindow();
        CampaignScreen.FocusWindow();
        return;
    }
    BlankMenuRecoveries = 0;
    Log("UT99Console blank menu: unlocking the console");
    Console.bLocked = False;
    for(W = FirstChildWindow; W != None; W = Next)
    {
        Next = W.NextSiblingWindow;
        if(W != Home && W != MenuBar && W != StatusBar) W.HideWindow();
    }
}

function bool HasDialog()
{
    local UWindowWindow W;
    for(W = FirstChildWindow; W != None; W = W.NextSiblingWindow)
        if(W != Home && W != MenuBar && W != StatusBar && W.bWindowVisible)
        {
            if(Home.bWindowVisible) Log("UT99Console dialog:"@W.Class);
            return True;
        }
    return False;
}

// Any remaining framed screen gets the same header and navigation. Complex
// server/console panels are clipped into the new frame, retaining their logic.
// Also called right after opening the server browser, so its desktop window is
// never drawn for a frame before the console page covers it.
function WrapNativeDialogs()
{
    local UWindowWindow W;
    for(W = FirstChildWindow; W != None; W = W.NextSiblingWindow)
        if(UWindowFramedWindow(W) != None && W.bWindowVisible && W != MenuBar)
        {
            // Server browser tabs can show their untitled floating info window
            // when first created. The console server page draws those details
            // itself, so hide it instead of wrapping it in an empty page.
            if(W.IsA('UBrowserInfoWindow'))
                W.HideWindow();
            else if(W.IsA('UBrowserMainWindow'))
                DialogScreen = UT99ConsoleDialog(CreateWindow(class'UT99ConsoleServers', 0, 0, WinWidth, WinHeight, W));
            else
                DialogScreen = UT99ConsoleDialog(CreateWindow(class'UT99ConsoleDialog', 0, 0, WinWidth, WinHeight, W));
            break;
        }
}

function Tick(float Delta)
{
    local UMenuBotmatchWindow MatchWindow;
    local UWindowFramedWindow ListWindow;
    local UWindowWindow CampaignWindow, W;
    local string NetworkError;
    local UWindowMessageBox NetworkDialog;
    Super.Tick(Delta);
    NavigationClock += Delta;
    if(IsGameplayMenu())
    {
        Console.bNoDrawWorld = False;
        if(!bLoggedGameplayMenu)
        {
            Log("UT99Console gameplay menu mode="@GetLevel().NetMode@"pauser="@GetLevel().Pauser);
            bLoggedGameplayMenu = True;
        }
    }
    else bLoggedGameplayMenu = False;
    if(Home == None)
        return;
    NetworkError = GetPlayerOwner().ConsoleCommand("ANDROID_TAKE_NET_ERROR");
    if(NetworkError != "")
    {
        Console.LaunchUWindow();
        // A root window has no framed parent for UWindowWindow.MessageBox.
        NetworkDialog = UWindowMessageBox(CreateWindow(class'UWindowMessageBox', 0, 0, 320, 180, Self));
        NetworkDialog.SetupMessageBox(NetworkErrorTitle, NetworkError, MB_OK, MR_OK, MR_OK);
    }
    // NetMode 3 is NM_Client: connected to a remote server.
    if(!bHasServerHistory && int(GetLevel().NetMode) == 3)
    {
        bHasServerHistory = True;
        SaveConfig();
    }
    Home.bActionThisTick = False;
    Home.UIClock += Delta;
    if(MatchScreen != None)
    {
        MatchScreen.bActionThisTick = False;
        MatchScreen.UIClock += Delta;
    }
    if(ListsScreen != None)
    {
        ListsScreen.bActionThisTick = False;
        ListsScreen.UIClock += Delta;
    }
    CampaignWindow = FindChildWindow(class'NewCharacterWindow');
    if(CampaignWindow == None || !CampaignWindow.bWindowVisible) CampaignWindow = FindChildWindow(class'ManagerWindow');
    if(CampaignWindow == None || !CampaignWindow.bWindowVisible) CampaignWindow = FindChildWindow(class'UTLadder');
    if(CampaignWindow == None || !CampaignWindow.bWindowVisible) CampaignWindow = FindChildWindow(class'MeshBrowser');
    if(CampaignWindow == None || !CampaignWindow.bWindowVisible) CampaignWindow = FindChildWindow(class'ObjectiveBrowser');
    if(CampaignWindow != None && CampaignWindow.bWindowVisible)
    {
        if(CampaignScreen != None) CampaignScreen.HideWindow();
        CampaignScreen = UT99ConsoleCampaign(CreateWindow(class'UT99ConsoleCampaign', 0, 0, WinWidth, WinHeight, CampaignWindow));
        MenuBar.HideWindow();
    }
    CampaignWindow = FindChildWindow(class'SlotWindow');
    if(CampaignWindow != None && CampaignWindow.bWindowVisible)
        SavesScreen = UT99ConsoleSaves(CreateWindow(class'UT99ConsoleSaves', 0, 0, WinWidth, WinHeight, CampaignWindow));
    MatchWindow = UMenuBotmatchWindow(FindChildWindow(class'UMenuBotmatchWindow'));
    if(MatchWindow != None && MatchWindow.bWindowVisible && !Console.bLocked)
    {
        MatchScreen = UT99ConsoleMatch(CreateWindow(class'UT99ConsoleMatch', 0, 0, WinWidth, WinHeight, MatchWindow));
        MatchScreen.FocusWindow();
    }
    if(MatchScreen != None && MatchScreen.bWindowVisible)
    {
        ListWindow = UWindowFramedWindow(FindChildWindow(class'UMenuMapListWindow'));
        if(ListWindow == None || !ListWindow.bWindowVisible)
            ListWindow = UWindowFramedWindow(FindChildWindow(class'UMenuMutatorWindow'));
        if(ListWindow != None && ListWindow.bWindowVisible)
            ListsScreen = UT99ConsoleLists(CreateWindow(class'UT99ConsoleLists', 0, 0, WinWidth, WinHeight, ListWindow));
    }
    WrapNativeDialogs();
    if(HasDialog() || Console.bQuickKeyEnable || Console.bLocked)
    {
        if(Home.bWindowVisible)
        {
            Log("UT99Console hiding home; quick="@Console.bQuickKeyEnable@"locked="@Console.bLocked);
            Home.HideWindow();
            if(!Console.bQuickKeyEnable && !Console.bLocked &&
                (MatchScreen == None || !MatchScreen.bWindowVisible))
                MenuBar.ShowWindow();
        }
    }
    else if(!Home.bWindowVisible)
    {
        MenuBar.CloseUp();
        MenuBar.HideWindow();
        Home.ShowWindow();
        Home.FocusWindow();
    }    if(DialogScreen != None && DialogScreen.bWindowVisible) MenuBar.HideWindow();
    CheckBlankMenu(Delta);

}

function bool ShouldPaintBackdrop()
{
    return Console.bUWindowActive && !Console.bQuickKeyEnable;
}

function Paint(Canvas C, float X, float Y)
{
    local int i;
    local Texture Background;
    local float CropHeight;
    // UTConsole also renders this root for bLeaveOnScreen tutorial messages
    // and speech while UWindow is closed. Those HUD overlays need a clear world.
    if(!ShouldPaintBackdrop())
        return;
    if(IsGameplayMenu() && (MatchScreen == None || !MatchScreen.bPreviewMap))
    {
        if(InStr(GetPlayerOwner().ConsoleCommand("ANDROID_MENU_BLUR"), "1") != -1) return;
        // Dim fallback for renderers without the Android blur command.
        C.Style = 4;
        C.DrawColor.R = 80; C.DrawColor.G = 80; C.DrawColor.B = 80;
        DrawStretchedTexture(C, 0, 0, WinWidth, WinHeight, Texture'UWindow.WhiteTexture');
        C.Style = 1;
        C.DrawColor.R = 255; C.DrawColor.G = 255; C.DrawColor.B = 255;
        return;
    }
    // UT's own tiled logo, tinted burgundy over a charcoal desktop.
    C.DrawColor.R = 12;
    C.DrawColor.G = 14;
    C.DrawColor.B = 20;
    DrawStretchedTexture(C, 0, 0, WinWidth, WinHeight, Texture'UWindow.WhiteTexture');
    if(MatchScreen != None && MatchScreen.bPreviewMap) return;
    Background = MapBackdrop;
    if(MatchScreen != None && MatchScreen.bWindowVisible && MatchScreen.MatchClient != None)
        Background = MatchScreen.MatchClient.ScreenshotWindow.Screenshot;
    if(Background != None)
    {
        CropHeight = Background.USize*WinHeight/WinWidth;
        PaintTintedBackdrop(C, Background, CropHeight);
        C.DrawColor.R = 255; C.DrawColor.G = 255; C.DrawColor.B = 255;
        return;
    }
    C.DrawColor.R = 40;
    C.DrawColor.G = 22;
    C.DrawColor.B = 24;
    for(i = 0; i < 12; i++)
        DrawStretchedTexture(C, (i%4)*WinWidth*0.25,
            (WinHeight-WinWidth*0.75)*0.5 + (i/4)*WinWidth*0.25, WinWidth*0.25, WinWidth*0.25,
            Backdrop[i]);
    C.DrawColor.R = 255;
    C.DrawColor.G = 255;
    C.DrawColor.B = 255;
}

// The backdrop is drawn in horizontal bands tinted darker towards the top and
// bottom (a vignette), so the logo and footer stay readable on any map shot.
function PaintTintedBackdrop(Canvas C, Texture Background, float CropHeight)
{
    local int i, Bands, Y0, Y1;
    local float T, Edge, Level;
    local float SrcTop;
    Bands = 24;
    SrcTop = (Background.VSize-CropHeight)*0.5;
    C.Style = 1;
    for(i = 0; i < Bands; i++)
    {
        T = (i+0.5)/Bands;
        Edge = FMin(T, 1.0-T)*2.0;      // 0 at the edges, 1 in the middle
        Level = 0.34+0.36*FMin(1.0, Edge*1.6);
        C.DrawColor.R = int(255*Level*1.00);
        C.DrawColor.G = int(255*Level*0.92);
        C.DrawColor.B = int(255*Level*0.90);
        Y0 = int(WinHeight*i/Bands);
        Y1 = int(WinHeight*(i+1)/Bands);
        DrawStretchedTextureSegment(C, 0, Y0, WinWidth, Y1-Y0, 0,
            SrcTop+CropHeight*i/Bands, Background.USize, CropHeight/Bands, Background);
    }
}

function CloseActiveWindow()
{
    if(DialogScreen != None && DialogScreen.bWindowVisible)
        DialogScreen.GoBack();
    else if(SavesScreen != None && SavesScreen.bWindowVisible)
        SavesScreen.GoBack();
    else if(CampaignScreen != None && CampaignScreen.bWindowVisible)
        CampaignScreen.GoBack();
    else if(ListsScreen != None && ListsScreen.bWindowVisible)
        ListsScreen.GoBack();
    else if(MatchScreen != None && MatchScreen.bWindowVisible)
        MatchScreen.GoBack();
    else if(Home != None && Home.bWindowVisible)
        Home.GoBack();
    else
        Super.CloseActiveWindow();
}

defaultproperties
{
    NetworkErrorTitle="CONNECTION FAILED"
    LookAndFeelClass="UT99ConsoleMenu.UT99ConsoleLookAndFeel"
    Backdrop(0)=Texture'UMenu.Icons.Bg11'
    Backdrop(1)=Texture'UMenu.Icons.Bg21'
    Backdrop(2)=Texture'UMenu.Icons.Bg31'
    Backdrop(3)=Texture'UMenu.Icons.Bg41'
    Backdrop(4)=Texture'UMenu.Icons.Bg12'
    Backdrop(5)=Texture'UMenu.Icons.Bg22'
    Backdrop(6)=Texture'UMenu.Icons.Bg32'
    Backdrop(7)=Texture'UMenu.Icons.Bg42'
    Backdrop(8)=Texture'UMenu.Icons.Bg13'
    Backdrop(9)=Texture'UMenu.Icons.Bg23'
    Backdrop(10)=Texture'UMenu.Icons.Bg33'
    Backdrop(11)=Texture'UMenu.Icons.Bg43'
}
