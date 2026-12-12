// A console-style browser of the actual UMenu lists, not duplicated game logic.
class UT99ConsoleHome extends UWindowWindow;

#exec TEXTURE IMPORT NAME=UT99Logo FILE=Textures\UT99Logo.pcx FLAGS=2 MIPS=OFF
#exec TEXTURE IMPORT NAME=UT99Cursor FILE=Textures\UT99Cursor.pcx FLAGS=2 MIPS=OFF

var UWindowPulldownMenu Page;
var UWindowPulldownMenu History[16];
var int HistoryRow[16], Depth, Row, FirstRow, Count, VisibleRows;
var UWindowList Entries[512];
var float MenuLeft, Top, Width, RowHeight;
var bool bActionThisTick;
var float UIClock, NextActionTime;
var localized string BackText, HintText, CampaignText, QuitText, FilesText;
var Font MenuFont;
var bool bScrollDrag;
var int LeaveRow, QuitRow, FilesRow;
var bool bUpdateAsked;
var int BackRow;
var localized string ResumeText, LeaveText, MainLocation, PauseLocation;
var localized string LANMenuText, InternetMenuText, AddressMenuText;

function string PageName(UWindowPulldownMenu P)
{
    if(P == None) return "";
    if(UWindowMenuBarItem(P.Owner) != None)
        return RemoveAmpersand(UWindowMenuBarItem(P.Owner).Caption);
    return RemoveAmpersand(UWindowPulldownMenuItem(P.Owner).Caption);
}

function string GetLocation()
{
    local string S;
    local int i;
    S = MainLocation;
    if(UT99ConsoleRoot(Root).IsGameplayMenu()) S = PauseLocation;
    for(i = 0; i < Depth; i++)
        if(History[i] != None) S = S$" / "$PageName(History[i]);
    if(Page != None) S = S$" / "$PageName(Page);
    return S;
}

function DrawLogo(Canvas C, float X, float Y, float LW, float LH)
{
    C.Style = 2;
    C.DrawColor.R = 255; C.DrawColor.G = 255; C.DrawColor.B = 255;
    DrawStretchedTexture(C, X, Y, LW, LH, Texture'UT99Logo');
}

// The selection marker: the Unreal "U" turning about its vertical axis in front
// of the highlighted row (like the spinning Q of the Quake II menu). The width
// follows |cos| of the angle and the back face is darker.
function DrawCursor(Canvas C, float RowX, float RowY, float RowH)
{
    local float Size, Angle, Scale, Shade, DrawX, DrawW;
    local bool bBack;
    Size = RowH*1.3;
    Angle = UIClock*4.2;
    Scale = Cos(Angle);
    Shade = 1.0;
    bBack = Scale < 0.0;
    if(bBack) { Scale = -Scale; Shade = 0.82; }
    Scale = FMax(Scale, 0.06);
    DrawW = Size*Scale;
    DrawX = RowX-Size-6+(Size-DrawW)*0.5;
    C.Style = 2;
    C.bNoSmooth = False;
    C.DrawColor.R = int(255*Shade); C.DrawColor.G = int(255*Shade); C.DrawColor.B = int(255*Shade);
    // Seen from behind the emblem is mirrored, as a real turn would show it.
    if(bBack)
        DrawStretchedTextureSegment(C, DrawX, RowY+(RowH-Size)*0.5, DrawW, Size, 128, 0, -128, 128, Texture'UT99Cursor');
    else
        DrawStretchedTexture(C, DrawX, RowY+(RowH-Size)*0.5, DrawW, Size, Texture'UT99Cursor');
    C.bNoSmooth = True;
    C.DrawColor.R = 255; C.DrawColor.G = 255; C.DrawColor.B = 255;
    C.Style = 1;
}

function DrawLocation(Canvas C, float Y)
{
    local float W, H, RuleW;
    local string S;
    S = GetLocation();
    C.Font = Root.Fonts[F_Bold];
    TextSize(C, S, W, H);
    if(W > WinWidth-16)
    {
        C.Font = Root.Fonts[F_Normal]; TextSize(C, S, W, H);
    }
    // Fading gold rules either side of the breadcrumb.
    RuleW = FMax(0, FMin(WinWidth*0.20, (WinWidth-W)*0.5-24));
    if(RuleW > 8)
    {
        UT99ConsoleLookAndFeel(LookAndFeel).FadeH(Self, C, (WinWidth-W)*0.5-12-RuleW, Y+H*0.5, RuleW, 1, 230, 174, 66, 0.0, 0.8);
        UT99ConsoleLookAndFeel(LookAndFeel).FadeH(Self, C, (WinWidth+W)*0.5+12, Y+H*0.5, RuleW, 1, 230, 174, 66, 0.8, 0.0);
    }
    C.Style = 1;
    C.DrawColor.R = 235; C.DrawColor.G = 180; C.DrawColor.B = 72;
    ClipText(C, FMax(8, (WinWidth-W)*0.5), Y, S);
}

function Created()
{
    Super.Created();
    SetAcceptsHotKeys(True);
    MenuFont = Font(DynamicLoadObject("UWindowFonts.UTFont40", class'Font'));
    BuildList();
    Log("UT99Console home created rows="@Count);
}

function WindowShown()
{
    Super.WindowShown();
    UT99ConsoleRoot(Root).ChooseMapBackdrop();
    // Once per launch, outside a match: let the app offer a newer release over this menu.
    if(!bUpdateAsked && !UT99ConsoleRoot(Root).IsGameplayMenu())
    {
        bUpdateAsked = True;
        GetPlayerOwner().ConsoleCommand("ANDROID_UPDATE_PROMPT");
    }
    if(Page != None)
    {
        Page.ShowWindow();
        Page.HideWindow();
        BuildList();
    }
}

function BuildList()
{
    local UWindowList I;
    local int j;
    local UMenuMultiplayerMenu M;
    local UTGameMenu GameMenu;
    for(j = 0; j < 512; j++)
        Entries[j] = None;
    Count = 0;
    QuitRow = -1;
    FilesRow = -1;
    M = UMenuMultiplayerMenu(Page);
    if(M != None)
    {
        if(M.LAN != None) Entries[Count++] = M.LAN;
        if(M.Browser != None) Entries[Count++] = M.Browser;
    }
    if(Page == None)
        I = UT99ConsoleRoot(Root).MenuBar.Items.Next;
    else
        I = Page.Items.Next;
    while(I != None && Count < 511)
    {
        // Separators and entries a mod registered without any name (the Demo Manager of
        // the 469 patch has none) would show up as empty rows.
        if((Page == None || (UWindowPulldownMenuItem(I).Caption != "-" && RemoveAmpersand(UWindowPulldownMenuItem(I).Caption) != "")) &&
           // Quit lives on the main page, not under the single player entries.
           (UTGameMenu(Page) == None || I != UTGameMenu(Page).Quit) &&
           (M == None || (I != M.LAN && I != M.Browser && I != M.Patch &&
                          (I != M.Reconnect || UT99ConsoleRoot(Root).bHasServerHistory))))
            Entries[Count++] = I;
        I = I.Next;
    }
    LeaveRow = -1;
    BackRow = -1;
    if(Page == None)
    {
        // In a match: Resume, Leave game, Quit close the list; outside one, Quit does.
        if(UT99ConsoleRoot(Root).IsGameplayMenu())
        {
            BackRow = Count++;
            LeaveRow = Count++;
        }
        // "Games and files" opens the launcher game data manager (outside a match only).
        if(!UT99ConsoleRoot(Root).IsGameplayMenu()) FilesRow = Count++;
        QuitRow = Count++;
        GameMenu = UTGameMenu(UT99ConsoleRoot(Root).MenuBar.GameItem.Menu);
        // Its items only exist once the menu has been shown.
        if(GameMenu != None && GameMenu.Quit == None) { GameMenu.ShowWindow(); GameMenu.HideWindow(); }
    }
    else BackRow = Count++;
    Row = Clamp(Row, 0, Max(0, Count-1));
}

function BeforePaint(Canvas C, float X, float Y)
{
    Width = FMin(WinWidth*0.70, WinHeight*1.20);
    MenuLeft = (WinWidth-Width)*0.5;
    Top = WinHeight*0.41;
    RowHeight = FClamp(WinHeight*0.075, 24, 44);
    VisibleRows = Max(1, int((WinHeight*0.47)/RowHeight));
    if(Row < FirstRow) FirstRow = Row;
    if(Row >= FirstRow+VisibleRows) FirstRow = Row-VisibleRows+1;
}

function string Caption(int Index)
{
    local string S;
    local UMenuMultiplayerMenu M;
    if(Index == BackRow)
    {
        if(Page == None && UT99ConsoleRoot(Root).IsGameplayMenu()) return ResumeText;
        return BackText;
    }
    if(Index == LeaveRow) return LeaveText;
    if(Index == FilesRow) return FilesText;
    if(Index == QuitRow)
    {
        if(UTGameMenu(UT99ConsoleRoot(Root).MenuBar.GameItem.Menu).Quit != None)
            return RemoveAmpersand(UTGameMenu(UT99ConsoleRoot(Root).MenuBar.GameItem.Menu).Quit.Caption);
        return QuitText;
    }
    if(Page == None)
    {
        if(Entries[Index] == UT99ConsoleRoot(Root).MenuBar.GameItem)
            return CampaignText;
        S = UWindowMenuBarItem(Entries[Index]).Caption;
    }
    else
    {
        M = UMenuMultiplayerMenu(Page);
        if(M != None)
        {
            if(Entries[Index] == M.LAN) return LANMenuText;
            if(Entries[Index] == M.Browser) return InternetMenuText;
            if(Entries[Index] == M.OpenLocation) return AddressMenuText;
        }
        S = UWindowPulldownMenuItem(Entries[Index]).Caption;
        if(UWindowPulldownMenuItem(Entries[Index]).bChecked) S = "[+] "$S;
        if(UWindowPulldownMenuItem(Entries[Index]).SubMenu != None) S = S$"  >";
    }
    return RemoveAmpersand(S);
}

function Paint(Canvas C, float X, float Y)
{
    local int i;
    local float YPos, TextW, TextH, LogoW, LogoX;
    local string S;
    local bool bSub;
    LogoW = FMin(WinWidth*0.70, WinHeight*0.82);
    LogoX = (WinWidth-LogoW)*0.5;
    C.Style = 2;
    C.DrawColor.R = 255; C.DrawColor.G = 255; C.DrawColor.B = 255;
    DrawLogo(C, LogoX, WinHeight*0.02, LogoW, LogoW*0.5);
    C.Style = 1;
    C.bNoSmooth = True;
    DrawLocation(C, WinHeight*0.35);
    C.Font = MenuFont;
    if(C.Font == None) C.Font = Root.Fonts[F_LargeBold];
    PaintShell(C);
    for(i = FirstRow; i < Min(Count, FirstRow+VisibleRows); i++)
    {
        YPos = Top+(i-FirstRow)*RowHeight;
        UT99ConsoleLookAndFeel(LookAndFeel).RowCard(Self, C, MenuLeft, YPos, Width, RowHeight-6, i == Row, UIClock);
        if(i == Row) DrawCursor(C, MenuLeft, YPos, RowHeight-6);
        C.Style = 1;
        C.DrawColor.R = 225; C.DrawColor.G = 220; C.DrawColor.B = 205;
        if(Page != None && Entries[i] != None && UWindowPulldownMenuItem(Entries[i]).bDisabled)
        { C.DrawColor.R = 105; C.DrawColor.G = 105; C.DrawColor.B = 105; }
        if(i == Row)
        { C.DrawColor.R = 255; C.DrawColor.G = 226; C.DrawColor.B = 150; }
        S = Caption(i);
        bSub = Right(S, 3) == "  >";
        if(bSub) S = Left(S, Len(S)-3);
        FitRowFont(C, S, Width-80);
        TextSize(C, S, TextW, TextH);
        ClipText(C, MenuLeft+26+TextShift(i), YPos+(RowHeight-6-TextH)*0.5, S);
        if(bSub)
        {
            C.Font = Root.Fonts[F_LargeBold];
            TextSize(C, ">", TextW, TextH);
            ClipText(C, MenuLeft+Width-TextW-22, YPos+(RowHeight-6-TextH)*0.5, ">");
        }
    }
    DrawScrollIndicator(C);
    PaintFooter(C, HintText);
}

// Soft vignette at the top and bottom so the logo and hints stay readable.
function float TextShift(int Index)
{
    if(Index == Row) return 4;
    return 0;
}

function PaintShell(Canvas C)
{
}

function PaintFooter(Canvas C, string S)
{
    local float TextW, TextH, BarY;
    BarY = int(WinHeight*0.925);
    UT99ConsoleLookAndFeel(LookAndFeel).Solid(Self, C, 0, BarY, WinWidth, WinHeight-BarY, 11, 9, 10);
    UT99ConsoleLookAndFeel(LookAndFeel).Rule(Self, C, WinWidth*0.10, BarY, WinWidth*0.80, 0.55);
    C.Style = 1;
    C.Font = Root.Fonts[F_Normal];
    C.DrawColor.R = 200; C.DrawColor.G = 196; C.DrawColor.B = 186;
    TextSize(C, S, TextW, TextH);
    ClipText(C, (WinWidth-TextW)*0.5, BarY+(WinHeight-BarY-TextH)*0.5-WinHeight*0.012, S);
}

function FitRowFont(Canvas C, string S, float AvailableWidth)
{
    local float W, H;
    C.Font = MenuFont;
    if(C.Font == None) C.Font = Root.Fonts[F_LargeBold];
    TextSize(C, S, W, H);
    if(W > AvailableWidth)
    {
        C.Font = Root.Fonts[F_LargeBold]; TextSize(C, S, W, H);
        if(W > AvailableWidth) C.Font = Root.Fonts[F_Bold];
    }
}

function DrawScrollIndicator(Canvas C)
{
    local float TrackH, ThumbH, ThumbY, TrackX;
    if(Count <= VisibleRows) return;
    TrackX = MenuLeft+Width+14;
    TrackH = VisibleRows*RowHeight-6;
    ThumbH = FMax(24, TrackH*VisibleRows/Count);
    ThumbY = Top+(TrackH-ThumbH)*FirstRow/Max(1, Count-VisibleRows);
    UT99ConsoleLookAndFeel(LookAndFeel).Solid(Self, C, TrackX, Top, 4, TrackH, 34, 26, 27);
    UT99ConsoleLookAndFeel(LookAndFeel).Solid(Self, C, TrackX, ThumbY, 4, ThumbH, 230, 174, 66);
}

function OpenPage(UWindowPulldownMenu NextPage)
{
    if(NextPage == None || Depth >= 16) return;
    History[Depth] = Page;
    HistoryRow[Depth++] = Row;
    Page = NextPage;
    // Let the original menu update connection/game-dependent disabled items.
    Page.ShowWindow();
    Page.HideWindow();
    Row = 0; FirstRow = 0;
    BuildList();
}

function ActivateRow()
{
    local UWindowPulldownMenuItem I;
    local UMenuMultiplayerMenu M;
    local UTGameMenu G;
    if(Count == 0) return;
    // Older controller paths emit Enter and a synthetic click in the same tick.
    if(bActionThisTick || UIClock < NextActionTime) return;
    bActionThisTick = True;
    NextActionTime = UIClock+0.20;
    if(Row == BackRow) { GoBack(); return; }
    if(Row == LeaveRow)
    {
        UT99ConsoleRoot(Root).LeaveGame();
        return;
    }
    if(Row == FilesRow)
    {
        GetPlayerOwner().ConsoleCommand("ANDROID_OPEN_GAME_FILES");
        return;
    }
    if(Row == QuitRow)
    {
        // The original Game menu's own Quit, with its confirmation.
        G = UTGameMenu(UT99ConsoleRoot(Root).MenuBar.GameItem.Menu);
        if(G != None && G.Quit != None)
        {
            G.BeforeExecuteItem(G.Quit);
            G.ExecuteItem(G.Quit);
        }
        return;
    }
    LookAndFeel.PlayMenuSound(Self, MS_MenuPullDown);
    if(Page == None)
        OpenPage(UWindowMenuBarItem(Entries[Row]).Menu);
    else
    {
        I = UWindowPulldownMenuItem(Entries[Row]);
        if(I.bDisabled) return;
        if(I.SubMenu != None)
            OpenPage(I.SubMenu);
        else
        {
            M = UMenuMultiplayerMenu(Page);
            if(M != None && (I == M.LAN || I == M.Browser || I == M.OpenLocation))
            {
                M.bOpenLAN = I == M.LAN;
                M.bOpenLocation = I == M.OpenLocation;
                M.LoadUBrowser();
                UT99ConsoleRoot(Root).WrapNativeDialogs();
                return;
            }
            Page.BeforeExecuteItem(I);
            Page.ExecuteItem(I);
            BuildList();
        }
    }
}

function GoBack()
{
    if(Depth == 0)
    {
        Root.Console.CloseUWindow();
        return;
    }
    Depth--;
    Page = History[Depth];
    Row = HistoryRow[Depth];
    FirstRow = 0;
    BuildList();
}

function bool HotKeyDown(int Key, float X, float Y)
{
    if(!bWindowVisible) return False;
    switch(Key)
    {
        case 0x26: Row = (Row+Count-1)%Max(1, Count); return True;
        case 0x28: Row = (Row+1)%Max(1, Count); return True;
        case 0x0D: ActivateRow(); return True;
        case 0x27: ActivateRow(); return True;
        case 0x25: GoBack(); return True;
        case 0x08: GoBack(); return True;
        case 0xC9: return UT99ConsoleRoot(Root).HandleBackButton(); // Joy2 / B, only while this home is visible.
    }
    return False;
}

function MouseMove(float X, float Y)
{
    local int Index;
    if(UT99ConsoleRoot(Root).bIgnoreSyntheticHover) return;
    if(bScrollDrag)
    {
        Row = Clamp(int((Y-Top)*Count/(VisibleRows*RowHeight)), 0, Count-1);
        return;
    }
    if(X < MenuLeft || X > MenuLeft+Width || Y < Top) return;
    Index = FirstRow+int((Y-Top)/RowHeight);
    if(Index < Count && Index < FirstRow+VisibleRows) Row = Index;
}

function LMouseDown(float X, float Y)
{
    // Down is used by both native pointer and the Android direct touch router.
    if(Count > VisibleRows && X > MenuLeft+Width && X < MenuLeft+Width+32 &&
       Y >= Top && Y < Top+VisibleRows*RowHeight)
    {
        bScrollDrag = True;
        Root.CaptureMouse(Self);
        MouseMove(X, Y);
        return;
    }
    if(X >= MenuLeft && X <= MenuLeft+Width && Y >= Top && Y < Top+Min(Count-FirstRow, VisibleRows)*RowHeight)
    {
        MouseMove(X, Y);
        ActivateRow();
    }
}

function LMouseUp(float X, float Y)
{
    if(bScrollDrag) Root.CancelCapture();
    bScrollDrag = False;
}

function Close(optional bool bByParent)
{
    if(bByParent)
    {
        Super.Close(bByParent);
        HideWindow();
    }
    else GoBack();
}

defaultproperties
{
    LANMenuText="LAN GAMES"
    InternetMenuText="INTERNET GAMES"
    AddressMenuText="JOIN BY SERVER ADDRESS"
    BackText="BACK"
    ResumeText="RESUME GAME"
    LeaveText="LEAVE GAME"
    MainLocation="MAIN MENU"
    PauseLocation="IN GAME"
    HintText="UP/DOWN: select   ENTER / A: confirm   ESC / B: back"
    CampaignText="SINGLE PLAYER"
    QuitText="QUIT"
    FilesText="GAMES AND FILES"
    bAcceptsFocus=True
}
