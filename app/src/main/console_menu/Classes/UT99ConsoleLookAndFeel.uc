// Flat console-style edit boxes, combos and buttons that match the menu rows,
// instead of the bevelled desktop controls of the gold look.
class UT99ConsoleLookAndFeel extends UMenuGoldLookAndFeel;

// 256-step ramp (gold to black, squared falloff), stretched and filtered by the GPU
// so the selection glow has no visible steps.
#exec TEXTURE IMPORT NAME=UT99Glow FILE=Textures\UT99Glow.pcx FLAGS=0 MIPS=OFF

// ---- Shared drawing helpers for the console menu. ----
// The port renders style 4 (modulated) unreliably, so panels are opaque and
// light is added with style 3 (translucent). Strips never overlap: additive
// seams would show as lines.
function Glow(UWindowWindow W, Canvas C, float X, float Y, float PW, float PH, int R, int G, int B, float Amount)
{
    C.Style = 3;
    C.DrawColor.R = int(R*Amount); C.DrawColor.G = int(G*Amount); C.DrawColor.B = int(B*Amount);
    W.DrawStretchedTexture(C, X, Y, PW, PH, Texture'UWindow.WhiteTexture');
    C.Style = 1;
}

function Solid(UWindowWindow W, Canvas C, float X, float Y, float PW, float PH, int R, int G, int B)
{
    C.Style = 1;
    C.DrawColor.R = R; C.DrawColor.G = G; C.DrawColor.B = B;
    W.DrawStretchedTexture(C, X, Y, PW, PH, Texture'UWindow.WhiteTexture');
}

// Horizontal additive gradient: Amount0 at the left edge, Amount1 at the right.
// One strip per few pixels keeps each step under 2 colour levels, so no bands show.
function FadeH(UWindowWindow W, Canvas C, float X, float Y, float PW, float PH, int R, int G, int B, float Amount0, float Amount1)
{
    local int i, N, X0, X1;
    local float T;
    N = Clamp(int(PW/5), 8, 160);
    for(i = 0; i < N; i++)
    {
        X0 = int(X+PW*i/N);
        X1 = int(X+PW*(i+1)/N);
        T = (i+0.5)/N;
        Glow(W, C, X0, Y, X1-X0, PH, R, G, B, Amount0+(Amount1-Amount0)*T);
    }
}

// Same, but the light falls off with the square of the distance: strong at the
// left edge and gone well before the right one, which hides any remaining step.
function FadeHQ(UWindowWindow W, Canvas C, float X, float Y, float PW, float PH, int R, int G, int B, float Amount)
{
    local int i, N, X0, X1;
    local float T;
    N = Clamp(int(PW/5), 8, 160);
    for(i = 0; i < N; i++)
    {
        X0 = int(X+PW*i/N);
        X1 = int(X+PW*(i+1)/N);
        T = 1.0-(i+0.5)/N;
        Glow(W, C, X0, Y, X1-X0, PH, R, G, B, Amount*T*T);
    }
}

// Thin gold rule that fades out towards both ends.
function Rule(UWindowWindow W, Canvas C, float X, float Y, float PW, float Amount)
{
    FadeH(W, C, X, Y, PW*0.5, 1, 230, 174, 66, 0.0, Amount);
    FadeH(W, C, X+PW*0.5, Y, PW*0.5, 1, 230, 174, 66, Amount, 0.0);
}

// A menu row: a faint lit strip with a hairline at rest. Selected: deep red
// body, a warm light that falls off from the gold edge, a soft bloom around the
// card and a bright top edge.
function RowCard(UWindowWindow W, Canvas C, float X, float Y, float PW, float PH, bool bSelected, float Clock)
{
    local float Pulse;
    X = int(X); Y = int(Y); PW = int(PW); PH = int(PH);
    if(!bSelected)
    {
        Glow(W, C, X, Y, PW, PH, 255, 235, 210, 0.07);
        Glow(W, C, X, Y+PH-1, PW, 1, 255, 235, 210, 0.16);
        return;
    }
    Pulse = 0.88+0.12*Sin(Clock*4.0);
    Glow(W, C, X-4, Y-4, PW+8, PH+8, 255, 150, 50, 0.07*Pulse);
    Glow(W, C, X-2, Y-2, PW+4, PH+4, 255, 150, 50, 0.10*Pulse);
    Solid(W, C, X, Y, PW, PH, 58, 11, 16);
    C.Style = 3;
    C.bNoSmooth = False;
    C.DrawColor.R = int(255*0.70*Pulse); C.DrawColor.G = int(255*0.70*Pulse); C.DrawColor.B = int(255*0.70*Pulse);
    W.DrawStretchedTextureSegment(C, X, Y, PW*0.60, PH, 1, 0, 250, 16, Texture'UT99Glow');
    C.bNoSmooth = True;
    C.Style = 1;
    Glow(W, C, X, Y, PW, 1, 255, 220, 140, 0.55);
    Glow(W, C, X, Y+PH-1, PW, 1, 230, 174, 66, 0.35);
    Solid(W, C, X, Y, 5, PH, 255, 209, 106);
}

function DrawPanel(UWindowWindow W, Canvas C, float X, float Y, float PW, float PH, bool bActive)
{
    C.Style = 1;
    // Gold outline, brighter on the focused control.
    if(bActive) { C.DrawColor.R = 255; C.DrawColor.G = 209; C.DrawColor.B = 106; }
    else { C.DrawColor.R = 190; C.DrawColor.G = 130; C.DrawColor.B = 48; }
    W.DrawStretchedTexture(C, X, Y, PW, PH, Texture'UWindow.WhiteTexture');
    C.DrawColor.R = 24; C.DrawColor.G = 17; C.DrawColor.B = 18;
    W.DrawStretchedTexture(C, X+1, Y+1, PW-2, PH-2, Texture'UWindow.WhiteTexture');
    C.DrawColor.R = 255; C.DrawColor.G = 255; C.DrawColor.B = 255;
}

function DrawLabel(UWindowDialogControl W, Canvas C, float X, float Y, string Text)
{
    if(Text == "") return;
    C.DrawColor.R = 255; C.DrawColor.G = 255; C.DrawColor.B = 255;
    W.ClipText(C, X, Y, Text);
}

function WhiteText(UWindowDialogControl W)
{
    W.TextColor.R = 255; W.TextColor.G = 255; W.TextColor.B = 255;
}

function Editbox_Draw(UWindowEditControl W, Canvas C)
{
    WhiteText(W.EditBox);
    DrawPanel(W, C, W.EditAreaDrawX, 0, W.EditBoxWidth, W.WinHeight, W.EditBox.bHasKeyboardFocus);
    DrawLabel(W, C, W.TextX, W.TextY, W.Text);
}

function Combo_Draw(UWindowComboControl W, Canvas C)
{
    WhiteText(W.EditBox);
    DrawPanel(W, C, W.EditAreaDrawX, 0, W.EditBoxWidth, W.WinHeight, W.EditBox.bHasKeyboardFocus || W.bListVisible);
    DrawLabel(W, C, W.TextX, W.TextY, W.Text);
}

function Button_DrawSmallButton(UWindowSmallButton B, Canvas C)
{
    C.Style = 1;
    if(B.bDisabled || !B.IsActive())
    {
        C.DrawColor.R = 70; C.DrawColor.G = 62; C.DrawColor.B = 60;
        B.DrawStretchedTexture(C, 0, 0, B.WinWidth, B.WinHeight, Texture'UWindow.WhiteTexture');
        C.DrawColor.R = 38; C.DrawColor.G = 33; C.DrawColor.B = 33;
        B.TextColor.R = 140; B.TextColor.G = 132; B.TextColor.B = 128;
    }
    else
    {
        C.DrawColor.R = 190; C.DrawColor.G = 130; C.DrawColor.B = 48;
        if(B.bMouseDown) { C.DrawColor.R = 255; C.DrawColor.G = 209; C.DrawColor.B = 106; }
        B.DrawStretchedTexture(C, 0, 0, B.WinWidth, B.WinHeight, Texture'UWindow.WhiteTexture');
        C.DrawColor.R = 91; C.DrawColor.G = 24; C.DrawColor.B = 25;
        if(B.bMouseDown) { C.DrawColor.R = 130; C.DrawColor.G = 36; C.DrawColor.B = 36; }
        B.TextColor.R = 255; B.TextColor.G = 230; B.TextColor.B = 170;
    }
    B.DrawStretchedTexture(C, 1, 1, B.WinWidth-2, B.WinHeight-2, Texture'UWindow.WhiteTexture');
    C.DrawColor.R = 255; C.DrawColor.G = 255; C.DrawColor.B = 255;
}
