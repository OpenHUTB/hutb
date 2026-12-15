// Copyright (c) OpenHUTB. All rights reserved.

using UnrealBuildTool;

public class UnderwaterScene : ModuleRules
{
    public UnderwaterScene(ReadOnlyTargetRules Target) : base(Target)
    {
        PCHUsage = PCHUsageMode.UseExplicitOrSharedPCHs;

        PublicDependencyModuleNames.AddRange(new string[]
        {
            "Core",
            "CoreUObject",
            "Engine"
        });

        // 编辑器视口相机 fallback（FEditorViewportClient）仅在 Editor 构建中需要。
        if (Target.bBuildEditor)
        {
            PrivateDependencyModuleNames.Add("UnrealEd");
        }
    }
}
