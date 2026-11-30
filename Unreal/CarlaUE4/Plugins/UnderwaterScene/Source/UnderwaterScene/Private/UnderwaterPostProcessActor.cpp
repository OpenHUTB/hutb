// Copyright (c) OpenHUTB. All rights reserved.

#include "UnderwaterPostProcessActor.h"

#include "UnderwaterSceneCameraUtils.h"
#include "Components/PostProcessComponent.h"
#include "Materials/MaterialInterface.h"
#include "Materials/Material.h"

AUnderwaterPostProcessActor::AUnderwaterPostProcessActor()
{
    PrimaryActorTick.bCanEverTick = true;

    PostProcess = CreateDefaultSubobject<UPostProcessComponent>(TEXT("PostProcess"));
    SetRootComponent(PostProcess);

    // 保持 Unbound：门控只控制组件启停，不改变后处理作用域。
    PostProcess->bUnbound = true;
    PostProcess->bEnabled = false; // 初始关闭，BeginPlay/Tick 根据相机位置判定
    PostProcess->Priority = 10.0f;
}

void AUnderwaterPostProcessActor::OnConstruction(const FTransform& Transform)
{
    Super::OnConstruction(Transform);

    if (!bAutoAssignUnderwaterMaterial || !PostProcess)
    {
        return;
    }

    // 已经有混合项就不再重复添加（OnConstruction 会被多次调用）
    if (PostProcess->Settings.WeightedBlendables.Array.Num() > 0)
    {
        return;
    }

    UMaterialInterface* UnderwaterMat = LoadObject<UMaterialInterface>(
        nullptr,
        TEXT("/OceanPlugin/Ocean/Materials/M_Underwater_PP.M_Underwater_PP"));

    if (!UnderwaterMat)
    {
        UE_LOG(LogTemp, Warning,
            TEXT("[UnderwaterPostProcess] 找不到 M_Underwater_PP，后处理未挂载"));
        return;
    }

    PostProcess->Settings.WeightedBlendables.Array.Add(
        FWeightedBlendable(1.0f, UnderwaterMat));

    UE_LOG(LogTemp, Log,
        TEXT("[UnderwaterPostProcess] 已挂载 M_Underwater_PP（权重 1.0）"));
}

void AUnderwaterPostProcessActor::BeginPlay()
{
    Super::BeginPlay();

    // BeginPlay 先按相机初始位置判定一次，避免无条件下默认全开。
    bGateInitialized = false;
    UpdateDepthGate();
}

void AUnderwaterPostProcessActor::Tick(float DeltaSeconds)
{
    Super::Tick(DeltaSeconds);

    UpdateDepthGate();
}

void AUnderwaterPostProcessActor::UpdateDepthGate()
{
    FVector CameraLocation;
    if (!UnderwaterSceneCameraUtils::GetViewCameraLocation(this, CameraLocation))
    {
        // 没有可用相机（例如尚未创建 PlayerController）时保持关闭，等下一帧再判定。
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

void AUnderwaterPostProcessActor::ApplyDepthGateState()
{
    if (PostProcess)
    {
        PostProcess->bEnabled = bIsUnderwater;
    }
}
