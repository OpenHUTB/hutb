// Copyright (c) OpenHUTB. All rights reserved.

#pragma once

#include "CoreMinimal.h"
#include "GameFramework/Actor.h"
#include "GameFramework/PlayerController.h"
#include "Camera/PlayerCameraManager.h"
#include "Engine/World.h"

#if WITH_EDITOR
#include "Editor.h"
#include "LevelEditorViewport.h"
#endif

namespace UnderwaterSceneCameraUtils
{
    /**
     * 取当前视角相机位置。
     * 运行时/PIE 使用 PlayerCameraManager::GetCameraLocation()；
     * 编辑器视口（未 PIE）没有 PlayerCameraManager，退化为活动视口的 FEditorViewportClient::GetViewLocation()。
     */
    inline bool GetViewCameraLocation(const AActor* Context, FVector& OutLocation)
    {
        if (!Context)
        {
            return false;
        }

        UWorld* World = Context->GetWorld();
        if (!World)
        {
            return false;
        }

        if (APlayerController* PlayerController = World->GetFirstPlayerController())
        {
            if (PlayerController->PlayerCameraManager)
            {
                OutLocation = PlayerController->PlayerCameraManager->GetCameraLocation();
                return true;
            }
        }

#if WITH_EDITOR
        if (GEditor)
        {
            if (FViewport* Viewport = GEditor->GetActiveViewport())
            {
                if (FEditorViewportClient* ViewportClient = static_cast<FEditorViewportClient*>(Viewport->GetClient()))
                {
                    OutLocation = ViewportClient->GetViewLocation();
                    return true;
                }
            }
        }
#endif

        return false;
    }
}
