// Copyright (c) OpenHUTB. All rights reserved.

#include "UnderwaterFogActor.h"

#include "UnderwaterSceneCameraUtils.h"
#include "Components/ExponentialHeightFogComponent.h"

AUnderwaterFogActor::AUnderwaterFogActor()
{
    PrimaryActorTick.bCanEverTick = true;

    Fog = CreateDefaultSubobject<UExponentialHeightFogComponent>(TEXT("Fog"));
    SetRootComponent(Fog);

    // 雾组件默认是 Movable，这里显式设一次，避免蓝图实例化时被改成 Static
    Fog->SetMobility(EComponentMobility::Movable);
}

void AUnderwaterFogActor::OnConstruction(const FTransform& Transform)
{
    Super::OnConstruction(Transform);

    if (!Fog)
    {
        return;
    }

    Fog->SetFogDensity(FogDensity);
    Fog->SetFogHeightFalloff(FogHeightFalloff);
    Fog->SetFogInscatteringColor(FogColor);
    Fog->SetFogMaxOpacity(FogMaxOpacity);
    Fog->SetStartDistance(StartDistance);
    Fog->SetFogCutoffDistance(FogCutoffDistance);

    // 实例上可能覆盖 FogDensity，下一次 Tick 重新缓存组件实际值。
    bFogDensityCached = false;
}

void AUnderwaterFogActor::BeginPlay()
{
    Super::BeginPlay();

    // BeginPlay 先按相机初始位置判定一次，避免无条件下默认全开。
    bGateInitialized = false;
    UpdateDepthGate();
}

void AUnderwaterFogActor::Tick(float DeltaSeconds)
{
    Super::Tick(DeltaSeconds);

    UpdateDepthGate();
}

void AUnderwaterFogActor::UpdateDepthGate()
{
    if (!Fog)
    {
        return;
    }

    if (!bFogDensityCached)
    {
        // 缓存组件实际密度（可能被蓝图实例覆盖），恢复时不用硬编码 0.02。
        CachedFogDensity = Fog->FogDensity;
        bFogDensityCached = true;
    }

    FVector CameraLocation;
    if (!UnderwaterSceneCameraUtils::GetViewCameraLocation(this, CameraLocation))
    {
        // 没有可用相机时保持关闭，等下一帧再判定。
        bIsUnderwater = false;
        ApplyDepthGateState();
        return;
    }

    if (!bGateInitialized)
    {
        bIsUnderwater = CameraLocation.Z < WaterLevelZ - Hysteresis;
        bGateInitialized = true;
        ApplyDepthGateState();
        return;
    }

    // 迟滞带：只有越过上下边界才切换，带内保持上一状态。
    if (bIsUnderwater)
    {
        if (CameraLocation.Z > WaterLevelZ + Hysteresis)
        {
            bIsUnderwater = false;
            ApplyDepthGateState();
        }
    }
    else if (CameraLocation.Z < WaterLevelZ - Hysteresis)
    {
        bIsUnderwater = true;
        ApplyDepthGateState();
    }
}

void AUnderwaterFogActor::ApplyDepthGateState()
{
    if (!Fog)
    {
        return;
    }

    // 用密度 0 表示禁用雾，恢复时使用 BeginPlay/OnConstruction 后缓存的原始密度。
    Fog->SetFogDensity(bIsUnderwater ? CachedFogDensity : 0.0f);
}
