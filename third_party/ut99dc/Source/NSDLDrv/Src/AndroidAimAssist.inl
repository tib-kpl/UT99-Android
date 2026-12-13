// Controller camera assistance. All state and actor access stays on SDL's game thread.
#ifdef PLATFORM_ANDROID
#include "AndroidAimAssistMath.h"

// SDL may not have initialized its event queue when Activity.onResume runs.
// Atomics preserve the initial preference and avoid UI/game-thread data races.
#include "AndroidAimSmoothing.h"
static std::atomic<int> AndroidAimRequestedLevel(2);
static std::atomic<int> AndroidAimRequestedController(0);
static std::atomic<float> AndroidAimRequestedStickX(0.f), AndroidAimRequestedStickY(0.f);
static INT AndroidAimLevel = -1;
static APawn* AndroidAimPrevious = NULL; // only compared with entries from the live PawnList

static AndroidAimMotion::Axis AndroidAimYawMotion, AndroidAimPitchMotion;
static void AndroidResetAim() {
    AndroidAimPrevious = NULL;
    AndroidAimYawMotion.Reset(); AndroidAimPitchMotion.Reset();
}
extern "C" JNIEXPORT void JNICALL Java_com_ast_ut99_GameActivity_nativeAimAssistSettings(JNIEnv*, jclass, jint Level)
{
    AndroidAimRequestedLevel.store(Clamp<INT>(Level, 0, 3));
}
extern "C" JNIEXPORT void JNICALL Java_com_ast_ut99_GameActivity_nativeAimAssistInput(JNIEnv*, jclass, jboolean Controller, jfloat RightX, jfloat RightY)
{
    AndroidAimRequestedStickX.store(Clamp<FLOAT>(RightX, -1.f, 1.f));
    AndroidAimRequestedStickY.store(Clamp<FLOAT>(RightY, -1.f, 1.f));
    AndroidAimRequestedController.store(Controller ? 1 : 0);
}

// Scale applied to the controller look input (read by UT99AndroidGameplayTickLookV41): slower when
// zoomed in and while the crosshair is on a target.
static FLOAT AndroidAimFriction = 1.f;

static void AndroidApplyAimAssist(UNSDLViewport* Viewport, FLOAT DeltaTime)
{
    GUT99AimLookScale = 1.f;
    INT Requested = AndroidAimRequestedLevel.load();
    if (AndroidAimLevel != Requested) {
        AndroidAimLevel = Requested;
        AndroidResetAim();
        const AndroidAimMotion::Profile& P = AndroidAimMotion::ProfileFor(AndroidAimLevel, true);
        UT99_ANDROID_SDL_LOGI("Android aim assist level=%d cone=%.1f response=%.1f speed=%.1f", AndroidAimLevel, P.cone, P.response, P.speed);
    }
    UBOOL AndroidAimController = AndroidAimRequestedController.load() != 0;
    static INT LastController = -1;
    if (LastController != AndroidAimController) {
        LastController = AndroidAimController;
        UT99_ANDROID_SDL_LOGI("Android aim controller=%d", LastController);
    }
    APlayerPawn* Player = Viewport->Actor;
    // These axes come from dispatch, before SDL consumes the motion event.
    // The legacy v47 mirrors are only updated in menus on the SDL input path.
    FLOAT Stick = Max(Abs(AndroidAimRequestedStickX.load()), Abs(AndroidAimRequestedStickY.load()));
    if (!AndroidAimLevel || !AndroidAimController || Stick > .65f || !Player
        || Player->Health <= 0 || !Player->Weapon || Player->bBehindView || Player->ViewTarget
        || Player->bShowMenu || Viewport->bShowWindowsMouse || !Player->PlayerReplicationInfo
        || Player->PlayerReplicationInfo->bIsSpectator)
    { AndroidResetAim(); return; }
    UObject* Console = (UObject*)Viewport->Console;
    if (Console && Console->GetStateFrame() && Console->GetStateFrame()->StateNode)
    {
        FName State = Console->GetStateFrame()->StateNode->GetFName();
        if (State == FName(TEXT("Typing")) || State == FName(TEXT("MenuTyping"))
            || State == FName(TEXT("KeyMenuing")) || State == FName(TEXT("Menuing")))
        { AndroidResetAim(); return; }
    }
    // Fail closed when team rules are unknown (e.g. during network map setup).
    if (!Player->GameReplicationInfo) { AndroidResetAim(); return; }
    const UBOOL TeamGame = Player->GameReplicationInfo->bTeamGame;
    const AndroidAimMotion::Profile& Profile = AndroidAimMotion::ProfileFor(AndroidAimLevel, true);
    // Zoom (sniper rifle scope): everything angular shrinks with the field of view, otherwise the
    // capture cone covers the whole scope and the correction speed is a violent jump on screen.
    const FLOAT Fov = Player->FovAngle > 5.f ? Player->FovAngle : 90.f;
    const UBOOL Zoomed = Fov < 75.f;
    const FLOAT ZoomScale = Zoomed ? Clamp<FLOAT>(appTan(Fov * PI / 360.f), .08f, 1.f) : 1.f;
    // Slow the stick look as well when zoomed, the same screen speed at any magnification.
    GUT99AimLookScale = Zoomed ? Clamp<FLOAT>(ZoomScale * 1.6f, .3f, 1.f) : 1.f;
    // Projectile weapons need a lead; instant hit weapons aim where the target is.
    const UBOOL Lead = Player->Weapon && !Player->Weapon->bInstantHit && Player->Weapon->ProjectileSpeed > 100.f;
    const FLOAT MaxRange = Zoomed ? 16384.f : 6144.f;
    FVector Eye = Player->Location + FVector(0, 0, Player->EyeHeight);
    FVector Forward = Player->ViewRotation.Vector();
    APawn* Best = NULL;
    FVector BestDirection(0, 0, 0);
    FLOAT BestScore = -1.f, BestError = 0.f, BestCone = 1.f;
    for (APawn* Target = Player->Level->PawnList; Target; Target = Target->nextPawn)
    {
        if (Target == Player || Target->bDeleteMe || Target->bHidden || Target->Health <= 0
            || !Target->bProjTarget || !Target->bIsPlayer || !Target->PlayerReplicationInfo) continue;
        APlayerReplicationInfo* PRI = Target->PlayerReplicationInfo;
        if (!AndroidAim::Opponent(TeamGame, Player->PlayerReplicationInfo->Team, PRI->Team, PRI->bIsSpectator)) continue;
        // Chest in the open, head and shoulders through a scope.
        FVector Point = Target->Location + FVector(0, 0, Target->CollisionHeight * (Zoomed ? .7f : .35f));
        FVector Direction = Point - Eye;
        FLOAT Distance = Direction.Size();
        if (Distance < 1.f || Distance > MaxRange) continue;
        if (Lead) {
            // Aim where the target will be when the projectile arrives (one refinement is enough).
            Point += Target->Velocity * (Distance / Player->Weapon->ProjectileSpeed);
            Direction = Point - Eye;
            Distance = Direction.Size();
            if (Distance < 1.f) continue;
        }
        Direction /= Distance;
        FLOAT Dot = Forward | Direction;
        UBOOL Previous = Target == AndroidAimPrevious;
        // A near target is large on screen: add its angular radius to the cone so it is captured
        // as easily as a distant one. Keep the current target a little longer than a new one.
        FLOAT BodyDegrees = appAtan(Target->CollisionRadius / Distance) * 180.f / PI;
        FLOAT ConeDegrees = (Profile.cone * 1.35f) * ZoomScale + Min(BodyDegrees, 8.f) + (Previous ? 3.f * ZoomScale + 1.f : 0.f);
        FLOAT Threshold = appCos(ConeDegrees * PI / 180.f);
        FLOAT Score = Dot + (Previous ? .003f : 0.f);
        if (Dot < Threshold || Score <= BestScore) continue;
        FCheckResult Hit(1.f);
        Player->GetLevel()->SingleLineCheck(Hit, Player, Point, Eye, TRACE_AllColliding);
        if (Hit.Time < 1.f && Hit.Actor != Target) continue;
        Best = Target; BestScore = Score; BestDirection = Point - Eye;
        BestError = acosf(Clamp<FLOAT>(Dot, -1.f, 1.f)) * 180.f / PI; BestCone = ConeDegrees;
    }
    AndroidAimPrevious = Best;
    if (!Best) { AndroidResetAim(); AndroidAimFriction += (1.f - AndroidAimFriction) * Min<FLOAT>(1.f, DeltaTime * 14.f); GUT99AimLookScale *= AndroidAimFriction; return; }
    // Sticky aim: the closer the crosshair is to the target, the slower the stick turns the view
    // (down to 45% on the strongest level), so the target is easy to stay on.
    FLOAT FrictionGoal = 1.f - (.18f * AndroidAimLevel) * (1.f - Clamp<FLOAT>(BestError / BestCone, 0.f, 1.f));
    AndroidAimFriction += (FrictionGoal - AndroidAimFriction) * Min<FLOAT>(1.f, DeltaTime * 14.f);
    GUT99AimLookScale *= AndroidAimFriction;

    FRotator Aim = BestDirection.Rotation();
    // Angular speed follows the zoom: the same on-screen motion at any magnification.
    const FLOAT Speed = Profile.speed * ZoomScale;
    INT Yaw = AndroidAimYawMotion.Step(AndroidAim::Angle(Aim.Yaw - Player->ViewRotation.Yaw), Profile.response, Speed, DeltaTime, Stick);
    INT Pitch = AndroidAimPitchMotion.Step(AndroidAim::Angle(Aim.Pitch - Player->ViewRotation.Pitch), Profile.response, Speed, DeltaTime, Stick);
    Player->ViewRotation.Yaw = (Player->ViewRotation.Yaw + Yaw) & 65535;
    Player->ViewRotation.Pitch = (Player->ViewRotation.Pitch + Pitch) & 65535;
}
#endif
