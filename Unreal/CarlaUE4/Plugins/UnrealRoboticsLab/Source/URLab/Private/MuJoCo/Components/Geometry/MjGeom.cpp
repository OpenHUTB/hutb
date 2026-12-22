// Copyright (c) 2026 Jonathan Embley-Riches. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// --- LEGAL DISCLAIMER ---
// UnrealRoboticsLab is an independent software plugin. It is NOT affiliated with, 
// endorsed by, or sponsored by Epic Games, Inc. "Unreal" and "Unreal Engine" are 
// trademarks or registered trademarks of Epic Games, Inc. in the US and elsewhere.
//
// This plugin incorporates third-party software: MuJoCo (Apache 2.0), 
// CoACD (MIT), and libzmq (MPL 2.0). See ThirdPartyNotices.txt for details.

#include "MuJoCo/Components/Geometry/MjGeom.h"
#include "Components/StaticMeshComponent.h"
#include "MuJoCo/Utils/MjXmlUtils.h"
#include "MuJoCo/Utils/MjUtils.h"
#include "MuJoCo/Utils/MjOrientationUtils.h"
#include "XmlNode.h"
#include "Utils/URLabLogging.h"
#include "MuJoCo/Components/Defaults/MjDefault.h"
#include "MuJoCo/Components/Defaults/MujocoDefaults.h"
#include "MuJoCo/Core/Spec/MjSpecWrapper.h"
#include "Utils/IO.h"
#include "Utils/MeshUtils.h"
#include "Misc/ScopedSlowTask.h"
#include "Chaos/TriangleMeshImplicitObject.h"
#include "PhysicsEngine/BodySetup.h"

#if WITH_EDITOR
#include "Engine/Blueprint.h"
#include "Engine/SCS_Node.h"
#include "Engine/SimpleConstructionScript.h"
#include "Kismet2/BlueprintEditorUtils.h"
#include "AssetToolsModule.h"
#include "IAssetTools.h"
#include "AutomatedAssetImportData.h"
#endif


UMjGeom::UMjGeom()
{
	PrimaryComponentTick.bCanEverTick = false;
    
    // 默认碰撞设置（与MuJoCo默认设置相同）
    Contype = MujocoDefaults::Geom::Contype;
    Conaffinity = MujocoDefaults::Geom::Conaffinity;
    bOverride_Pos = false;
    bOverride_Quat = false;
}


void UMjGeom::ImportFromXml(const FXmlNode* Node)
{
    FMjCompilerSettings DefaultSettings;
    ImportFromXml(Node, DefaultSettings);
}

// 把 MuJoCo 的 <geom> XML 节点解析并导入到 Unreal 里的 UMjGeom 组件实例中
void UMjGeom::ImportFromXml(const FXmlNode* Node, const FMjCompilerSettings& CompilerSettings)
{
    if (!Node) return;

    // 物理参数：https://mujoco.readthedocs.io/en/stable/XMLreference.html
    MjXmlUtils::ReadAttrFloatArray(Node, TEXT("friction"), Friction, bOverride_Friction);  // 摩擦
    MjXmlUtils::ReadAttrFloatArray(Node, TEXT("solref"), SolRef, bOverride_SolRef);        // 约束求解器参数: 求解器参考（solver reference），比如 参考加速度
    MjXmlUtils::ReadAttrFloatArray(Node, TEXT("solimp"), SolImp, bOverride_SolImp);        // 约束求解器参数：求解器实现（solver imp？）
    MjXmlUtils::ReadAttrFloat(Node, TEXT("density"), Density, bOverride_Density);          // 密度
    MjXmlUtils::ReadAttrFloat(Node, TEXT("mass"), Mass, bOverride_Mass);                   // 质量
    MjXmlUtils::ReadAttrFloat(Node, TEXT("margin"), Margin, bOverride_Margin);             // 范围
    MjXmlUtils::ReadAttrFloat(Node, TEXT("gap"), Gap, bOverride_Gap);                      // 间隙
    MjXmlUtils::ReadAttrInt(Node, TEXT("condim"), Condim, bOverride_Condim);               // Contact dimensionality：接触坐标系中接触力/扭矩的维度：https://mujoco.readthedocs.io/en/stable/computation/index.html#cocontact
    MjXmlUtils::ReadAttrInt(Node, TEXT("contype"), Contype, bOverride_Contype);            // contact type
    MjXmlUtils::ReadAttrInt(Node, TEXT("conaffinity"), Conaffinity, bOverride_Conaffinity);  // contact affinity
    MjXmlUtils::ReadAttrInt(Node, TEXT("priority"), Priority, bOverride_Priority);         // 
    MjXmlUtils::ReadAttrInt(Node, TEXT("group"), Group, bOverride_Group);                  // 位点所属的整数数组，可视化工具可以使用此属性来启用和禁用整个位点组的渲染

    // 视觉
    TArray<float> RgbaParts;
    if (MjXmlUtils::ReadAttrFloatArray(Node, TEXT("rgba"), RgbaParts, bOverride_Rgba))
    {
        if (RgbaParts.Num() >= 4)
            Rgba = FLinearColor(RgbaParts[0], RgbaParts[1], RgbaParts[2], RgbaParts[3]);
    }
    
    // 类型 & 大小
    FString TypeStr = Node->GetAttribute(TEXT("type"));
    bOverride_Type = !TypeStr.IsEmpty();
    if (bOverride_Type)
    {
        if (TypeStr == "plane") Type = EMjGeomType::Plane;
        else if (TypeStr == "hfield") Type = EMjGeomType::Hfield;
        else if (TypeStr == "sphere") Type = EMjGeomType::Sphere;
        else if (TypeStr == "capsule") Type = EMjGeomType::Capsule;
        else if (TypeStr == "ellipsoid") Type = EMjGeomType::Ellipsoid;
        else if (TypeStr == "cylinder") Type = EMjGeomType::Cylinder;
        else if (TypeStr == "box") Type = EMjGeomType::Box;
        else if (TypeStr == "mesh") Type = EMjGeomType::Mesh;
        else if (TypeStr == "sdf") Type = EMjGeomType::SDF;
    }
    
    // 类名
    MjXmlUtils::ReadAttrString(Node, TEXT("class"), MjClassName);

    // 网格名称 & 隐式检测
    FString MeshAttr;
    if (MjXmlUtils::ReadAttrString(Node, TEXT("mesh"), MeshAttr))
    {
        MeshName = MeshAttr;
        
        // 如果在 XML 中没有明确设置 Type，但我们有一个 mesh 属性，就假设为 Mesh
        if (!bOverride_Type)
        {
            Type = EMjGeomType::Mesh;
            bOverride_Type = true;
            UE_LOG(LogURLabImport, Log, TEXT("[MjGeom::ImportFromXml] '%s' -> Implicitly setting Type to Mesh due to mesh attribute."), *GetName());
        }
    }
    
    TArray<float> SizeParts;
    if (MjXmlUtils::ReadAttrFloatArray(Node, TEXT("size"), SizeParts, bOverride_Size))
    {
        SizeParamsCount = SizeParts.Num();
        // 直接从解析的部分填充大小，
        // 这样 1 或 2 元素的大小字符串（球体、胶囊/圆柱体）就能被正确存储。
        // ParseVector 需要 3 个值，对较短的字符串会返回零。
        Size = FVector::ZeroVector;
        if (SizeParts.Num() >= 1) Size.X = SizeParts[0];
        if (SizeParts.Num() >= 2) Size.Y = SizeParts[1];
        if (SizeParts.Num() >= 3) Size.Z = SizeParts[2];
    }
    
    // 支持 "fromto" (覆盖 pos/quat/size)
    FString FromToStr = Node->GetAttribute(TEXT("fromto"));
    
    UE_LOG(LogURLabImport, Verbose, TEXT("[MjGeom::ImportFromXml] '%s' TypeStr='%s' bOverride_Type=%s bOverride_Size=%s Size=%s"),
        *GetName(), *TypeStr, bOverride_Type ? TEXT("TRUE") : TEXT("FALSE"),
        bOverride_Size ? TEXT("TRUE") : TEXT("FALSE"), *Size.ToString());
    
    if (!FromToStr.IsEmpty())
    {
         UE_LOG(LogURLabImport, Verbose, TEXT("  - FromToStr: '%s' (Resolving to pos/quat/size)"), *FromToStr);

         if (MjUtils::ParseFromTo(FromToStr, FromToStart, FromToEnd))
         {
             // 把 fromto 分解成明确的位姿、四元数、大小——和 MuJoCo 内部做的分解一样。
             FVector Midpoint = (FromToStart + FromToEnd) * 0.5f;
             SetRelativeLocation(Midpoint);
             bOverride_Pos = true;

             FVector Dir = (FromToEnd - FromToStart).GetSafeNormal();
             if (!Dir.IsNearlyZero())
             {
                 FQuat Rot = FQuat::FindBetweenNormals(FVector(0.f, 0.f, 1.f), Dir);
                 SetRelativeRotation(Rot);
             }
             bOverride_Quat = true;

             float HalfLength = (FromToEnd - FromToStart).Size() * 0.5f / 100.0f;

             if (Type == EMjGeomType::Box || Type == EMjGeomType::Ellipsoid)
             {
                 Size.Z = HalfLength;
                 SizeParamsCount = FMath::Max(SizeParamsCount, 3);
             }
             else
             {
                 Size.Y = HalfLength;
                 SizeParamsCount = FMath::Max(SizeParamsCount, 2);
             }
             // 只有在元素也有明确的尺寸属性时，才标记尺寸为被覆盖。
             // fromto 的半长度存储在 Size.Y/Z 中，
             // 但半径（Size.X）可能来自父级默认值——不要通过写 size[0]=0 来覆盖它。
             bFromToResolvedHalfLength = true;
             bOverride_FromTo = false;

             UE_LOG(LogURLabImport, Verbose, TEXT("[MjGeom] '%s' FromTo resolved: pos=%s, halfLen=%.4f, size=(%.4f, %.4f, %.4f)"),
                *GetName(), *Midpoint.ToString(), HalfLength, Size.X, Size.Y, Size.Z);
         }
    }
    
    else
    {
        FString PosStr = Node->GetAttribute(TEXT("pos"));
        bOverride_Pos = !PosStr.IsEmpty();
        if (bOverride_Pos)
        {
            FVector MjPos = MjXmlUtils::ParseVector(PosStr);
            double p[3] = { (double)MjPos.X, (double)MjPos.Y, (double)MjPos.Z };
            SetRelativeLocation(MjUtils::MjToUEPosition(p));
        }
        else
        {
            SetRelativeLocation(FVector::ZeroVector);
            bOverride_Pos = false;
        }

        // 朝向（四元数、轴角、欧拉角、XY轴、Z轴 — 优先顺序）
        double MjQuat[4];
        bOverride_Quat = MjOrientationUtils::OrientationToMjQuat(Node, CompilerSettings, MjQuat);
        if (bOverride_Quat)
        {
            SetRelativeRotation(MjUtils::MjToUERotation(MjQuat));
        }
        else
        {
            bOverride_Quat = false;
            SetRelativeRotation(FQuat::Identity);
        }
    }

    // 名称
    FString NameStr = Node->GetAttribute(TEXT("name"));
    if (!NameStr.IsEmpty())
    {
         UE_LOG(LogURLabImport, Verbose, TEXT("[MjGeom] Parsed name: %s"), *NameStr);
    }

    if (MjXmlUtils::ReadAttrString(Node, TEXT("material"), MaterialName))
    {
        UE_LOG(LogURLabImport, Log, TEXT("[MjGeom XML Import] '%s' -> Material: '%s'"), *GetName(), *MaterialName);
    }

    UE_LOG(LogURLabImport, Log, TEXT("[MjGeom XML Import] '%s' -> Contype: %s (%d), Conaffinity: %s (%d)"), 
        *GetName(), 
        bOverride_Contype ? TEXT("Set") : TEXT("Inherited"), Contype,
        bOverride_Conaffinity ? TEXT("Set") : TEXT("Inherited"), Conaffinity);

    // 将这个几何体标记为通过 XML 导入生成。
    // 用户创建的组件（bWasImported=false）使用 ShouldOverrideSize() 来始终导出它们的 UE 缩放，
    // 即使从未设置 bOverride_Size。
    bWasImported = true;
}

void UMjGeom::ExportTo(mjsGeom* Geom, mjsDefault* Default)
{
    if (!Geom) return;


    if (!bOverride_Type && !MeshName.IsEmpty())
    {
        Type = EMjGeomType::Mesh;
        bOverride_Type = true;
    }

    int mjtType = mjGEOM_MESH;
    switch(Type)
    {
        case EMjGeomType::Plane:    mjtType = mjGEOM_PLANE;    break;
        case EMjGeomType::Hfield:   mjtType = mjGEOM_HFIELD;   break;
        case EMjGeomType::Sphere:   mjtType = mjGEOM_SPHERE;   break;
        case EMjGeomType::Capsule:  mjtType = mjGEOM_CAPSULE;  break;
        case EMjGeomType::Ellipsoid:mjtType = mjGEOM_ELLIPSOID;break;
        case EMjGeomType::Cylinder: mjtType = mjGEOM_CYLINDER; break;
        case EMjGeomType::Box:      mjtType = mjGEOM_BOX;      break;
        case EMjGeomType::Mesh:     mjtType = mjGEOM_MESH;     break;
        case EMjGeomType::SDF:      mjtType = mjGEOM_SDF;      break;
    }

    if (bOverride_Type) Geom->type = (mjtGeom)mjtType;
    
    bool bHasDefault = (Default != nullptr);
    int DefaultTypeInt = bHasDefault ? Default->geom->type : -1;
    int FinalType = bOverride_Type ? mjtType : (bHasDefault ? DefaultTypeInt : mjtType);
    
    if (FinalType == mjGEOM_MESH && !MeshName.IsEmpty())
    {
        mjs_setString(Geom->meshname, TCHAR_TO_UTF8(*MeshName));
    }

    if (bOverride_FromTo)
    {
        // 遗留路径：如果有人在编辑器中手动设置了 fromto（不是通过导入），
        // 就直接传递给 MuJoCo 原始数据。
        double Start[3], End[3];
        MjUtils::UEToMjPosition(FromToStart, Start);
        MjUtils::UEToMjPosition(FromToEnd, End);

        Geom->fromto[0] = Start[0]; Geom->fromto[1] = Start[1]; Geom->fromto[2] = Start[2];
        Geom->fromto[3] = End[0];   Geom->fromto[4] = End[1];   Geom->fromto[5] = End[2];
        UE_LOG(LogURLabBind, Log, TEXT("[MjGeom] Geom '%s' using raw fromto (manual override)"), *GetName());
    }
    else
    {
        FVector Location = GetRelativeLocation();
        FQuat Quat = GetRelativeRotation().Quaternion();
        if (bHasFallbackBoxCenter)
        {
            // FallbackBoxCenter 在 geom 局部空间（UE cm），按 geom 姿态转到父级空间后
            // 叠加到 geom 位置，仅用于导出 Geom->pos。
            Location += Quat.RotateVector(FallbackBoxCenter);
        }
        if (!Location.IsZero())
        {
            double pos[3] = { 0, 0, 0 };
            MjUtils::UEToMjPosition(Location, pos);
            Geom->pos[0] = pos[0];
            Geom->pos[1] = pos[1];
            Geom->pos[2] = pos[2];
        }

        if (!Quat.IsIdentity())
        {
            double quat[4] = { 1, 0, 0, 0 };
            MjUtils::UEToMjRotation(Quat, quat);
            Geom->quat[0] = quat[0];
            Geom->quat[1] = quat[1];
            Geom->quat[2] = quat[2];
            Geom->quat[3] = quat[3];
        }
    }

    if (bFromToResolvedHalfLength && !bOverride_Size)
    {
        // FromTo 已解析：只写半长槽
        if (Type == EMjGeomType::Box || Type == EMjGeomType::Ellipsoid)
        {
            Geom->size[2] = Size.Z;
        }
        else
        {
            Geom->size[1] = Size.Y;
        }
    }
    else if (bOverride_Size)
    {
        if (SizeParamsCount >= 1) Geom->size[0] = Size.X;
        if (SizeParamsCount >= 2) Geom->size[1] = Size.Y;
        if (SizeParamsCount >= 3) Geom->size[2] = Size.Z;

        if (SizeParamsCount == 0)
        {
            Geom->size[0] = Size.X;
            Geom->size[1] = Size.Y;
            Geom->size[2] = Size.Z;
        }
    }

    if (bOverride_Friction)
    {
        for (int i = 0; i < Friction.Num() && i < 3; ++i)
        {
            Geom->friction[i] = Friction[i];
        }
    }

    if (bOverride_SolRef)
    {
        for (int i = 0; i < SolRef.Num() && i < 2; ++i)
        {
            Geom->solref[i] = SolRef[i];
        }
    }

    if (bOverride_SolImp)
    {
        for (int i = 0; i < SolImp.Num() && i < 5; ++i)
        {
            Geom->solimp[i] = SolImp[i];
        }
    }

    if (bOverride_Density)
        Geom->density = Density;

    if (bOverride_Mass)
        Geom->mass = Mass;
    
    if (bOverride_Margin)
        Geom->margin = Margin;
    
    if (bOverride_Gap)
        Geom->gap = Gap;

    if (bOverride_Condim)
        Geom->condim = Condim;

    if (bOverride_Contype)
        Geom->contype = Contype;
        
    if (bOverride_Conaffinity)
        Geom->conaffinity = Conaffinity;

    if (bOverride_Priority)
        Geom->priority = Priority;
        
    if (bOverride_Group)
        Geom->group = Group;

    if (bOverride_Rgba)
    {
        Geom->rgba[0] = Rgba.R;
        Geom->rgba[1] = Rgba.G;
        Geom->rgba[2] = Rgba.B;
        Geom->rgba[3] = Rgba.A;
    }
}

void UMjGeom::Bind(mjModel* Model, mjData* Data, const FString& Prefix)
{
    Super::Bind(Model, Data, Prefix);
    m_GeomView = BindToView<GeomView>(Prefix);

    if (m_GeomView.id != -1)
    {
        m_ID = m_GeomView.id;
        SyncUnrealTransformFromMj();
        UE_LOG(LogURLabBind, Log, TEXT("[MjGeom] Successfully bound '%s' to ID %d (MjName: %s)"), *GetName(), m_ID, *MjName);
    }
    else
    {
        UE_LOG(LogURLabBind, Warning, TEXT("[MjGeom] Geom '%s' FAILED bind. Prefix: %s, MjName: %s"), 
            *GetName(), *Prefix, *MjName);
    }
}

void UMjGeom::UpdateGlobalTransform()
{
    if (m_GeomView._m && m_GeomView._d && m_GeomView.id >= 0)
    {
        // 从 MuJoCo 获取世界位置
        FVector WorldPos = MjUtils::MjToUEPosition(m_GeomView.xpos);
        FQuat WorldRot;
        mjtNum quat[4];
        mju_mat2Quat(quat, m_GeomView.xmat);
        WorldRot = MjUtils::MjToUERotation(quat);
        
        SetWorldLocation(WorldPos);
        SetWorldRotation(WorldRot);
    }
}

FVector UMjGeom::GetWorldLocation() const
{
    if (m_GeomView._m && m_GeomView._d && m_GeomView.id >= 0)
    {
        return MjUtils::MjToUEPosition(m_GeomView.xpos);
    }
    return GetComponentLocation();
}

void UMjGeom::SetFriction(float NewFriction)
{
    if (Friction.Num() == 0) Friction.Add(NewFriction);
    else Friction[0] = NewFriction;
    bOverride_Friction = true;
    
    // 如果已绑定，更新运行时模型
    if (m_GeomView._m && m_GeomView._d && m_GeomView.id >= 0 && m_GeomView.friction)
    {
        m_GeomView.friction[0] = NewFriction;
    }
}

void UMjGeom::SyncUnrealTransformFromMj()
{
    // 基础实现什么也不做，专门针对原始子类型。
}

FString UMjGeom::GetResolvedMaterialName() const
{
    // Explicit material on this geom wins
    if (!MaterialName.IsEmpty()) return MaterialName;

    // 遍历默认类链
    if (UMjDefault* Def = FindEditorDefault())
    {
        TSet<FString> Visited;
        UMjDefault* Cur = Def;
        while (Cur && !Visited.Contains(Cur->ClassName))
        {
            Visited.Add(Cur->ClassName);
            if (UMjGeom* G = Cur->FindChildOfType<UMjGeom>())
            {
                if (!G->MaterialName.IsEmpty()) return G->MaterialName;
            }
            Cur = Cur->ParentClassName.IsEmpty() ? nullptr
                : FindDefaultByClassName(GetOwner(), Cur->ParentClassName);
        }
    }

    return FString(); // 未找到材质
}

#if WITH_EDITOR
void UMjGeom::PostEditChangeProperty(FPropertyChangedEvent& PropertyChangedEvent)
{
    Super::PostEditChangeProperty(PropertyChangedEvent);

    FName PropertyName = (PropertyChangedEvent.Property != nullptr) ? PropertyChangedEvent.Property->GetFName() : NAME_None;
    FName MemberPropertyName = (PropertyChangedEvent.MemberProperty != nullptr) ? PropertyChangedEvent.MemberProperty->GetFName() : NAME_None;

    // 如果用户在编辑器中手动更改了缩放比例，就标记为覆盖。
    if (PropertyName == FName(TEXT("RelativeScale3D")) || MemberPropertyName == FName(TEXT("RelativeScale3D")))
    {
        // 如果比例没有真正发生实质性变化，就不要自动覆盖
        if (!GetRelativeScale3D().Equals(FVector(1.0f)))
        {
            bOverride_Size = true;
            UE_LOG(LogURLab, Log, TEXT("[MjGeom] User manually changed Scale for '%s'. Marking bOverride_Size = true."), *GetName());
        }
    }

    // 当 DefaultClass 变化时同步 MjClassName
    if (PropertyName == GET_MEMBER_NAME_CHECKED(UMjGeom, DefaultClass))
    {
        if (DefaultClass)
            MjClassName = DefaultClass->ClassName;
        else
            MjClassName.Empty();
    }

    // 将 OverrideMaterial 应用到可视网格上
    if (PropertyName == GET_MEMBER_NAME_CHECKED(UMjGeom, OverrideMaterial) ||
        MemberPropertyName == GET_MEMBER_NAME_CHECKED(UMjGeom, OverrideMaterial))
    {
        // ApplyOverrideMaterial(OverrideMaterial);
    }
}
#endif

void UMjGeom::ApplyOverrideMaterial(UMaterialInterface* Material)
{
    // 基础实现是无操作的。
    // 网格几何体的导入材质不应该被覆盖
    // ——它们已经有了从导入流程来的材质。
    // 原始子类（Box、Sphere、Cylinder）通过直接访问 VisualizerMesh 来重写这一点。
}

void UMjGeom::RegisterToSpec(FMujocoSpecWrapper& Wrapper, mjsBody* ParentBody)
{
    if (!ParentBody) return;
    if (bDisabledByDecomposition) return; // 分解的源几何体 — 改为注册 hull 子几何体
    bHasFallbackBoxCenter = false;
    FallbackBoxCenter = FVector::ZeroVector;

    // 当 MjClassName 为空时，
    // 传递 nullptr 以使 MuJoCo 自动应用父体的子类默认值（MuJoCo 3.x spec API 行为）。
    // 只有在显式设置类名时才解决显式默认。
    mjsDefault* SpecDef = nullptr;
    if (!MjClassName.IsEmpty())
    {
        SpecDef = mjs_findDefault(Wrapper.Spec, TCHAR_TO_UTF8(*MjClassName));
        if (!SpecDef) SpecDef = mjs_getSpecDefault(Wrapper.Spec);
    }

    mjsGeom* geom = mjs_addGeom(ParentBody, SpecDef);
    m_SpecElement = geom->element;

    FString NameToRegister = MjName.IsEmpty() ? GetName() : MjName;
    FString UniqueName = Wrapper.GetUniqueName(NameToRegister, mjOBJ_GEOM, GetOwner());
    mjs_setName(geom->element, TCHAR_TO_UTF8(*UniqueName));
    MjName = UniqueName;

    TArray<FString> ExtraMeshNames;
    UStaticMeshComponent* MeshSourceSMC = nullptr;

    if (Type == EMjGeomType::Mesh)
    {
        if (bIsDecomposedHull && !MeshName.IsEmpty())
        {
            // Hull sub-geom: 编辑器分解中已经存在 OBJ 文件。
            // MeshName 格式："{AssetName}_{index}" → 文件："Complex_{AssetName}_sub_{index}.obj"
            int32 LastUnderscore;
            FString BaseAssetName = MeshName;
            FString IndexStr = TEXT("0");
            if (MeshName.FindLastChar('_', LastUnderscore))
            {
                BaseAssetName = MeshName.Left(LastUnderscore);
                IndexStr = MeshName.Mid(LastUnderscore + 1);
            }

            FString SubDir = Wrapper.MeshCacheSubDir.IsEmpty() ? TEXT("Shared") : Wrapper.MeshCacheSubDir;
            FString ObjPath = FString::Printf(TEXT("%s/URLab/ConvertedMeshes/%s/Complex_%s_sub_%s.obj"),
                *FPaths::ProjectSavedDir(), *SubDir, *BaseAssetName, *IndexStr);
            FString ObjFullPath = FPaths::ConvertRelativePathToFull(ObjPath);

            if (FPaths::FileExists(ObjFullPath))
            {
                Wrapper.AddMeshAsset(MeshName, ObjFullPath, FVector::OneVector);
            }
            else
            {
                // 回退：将子可视化 SMC 导出为简单的凸网格。
                // 这会重新导出已经分解的外壳几何体，而不是重新运行 CoACD。
                UE_LOG(LogURLab, Warning, TEXT("[MjGeom] Hull OBJ not found at '%s'. Re-exporting from child SMC."), *ObjFullPath);
                TArray<USceneComponent*> FallbackChildren;
                GetChildrenComponents(true, FallbackChildren);
                for (USceneComponent* Child : FallbackChildren)
                {
                    if (UStaticMeshComponent* SMC = Cast<UStaticMeshComponent>(Child))
                    {
                        TArray<FString> Names = Wrapper.PrepareMeshForMuJoCo(SMC, false);
                        if (Names.Num() > 0)
                        {
                            MeshName = Names[0];
                        }
                        break;
                    }
                }
            }
        }
        else
        {
            // Normal geom：找到子 SMC 并准备网格（复杂情况下可能运行CoACD）
            TArray<USceneComponent*> Children;
            GetChildrenComponents(true, Children);

            for (USceneComponent* Child : Children)
            {
                if (UStaticMeshComponent* SMC = Cast<UStaticMeshComponent>(Child))
                {
                    MeshSourceSMC = SMC;
                    TArray<FString> AssetNames = Wrapper.PrepareMeshForMuJoCo(SMC, bComplexMeshRequired);
                    if (AssetNames.Num() > 0)
                    {
                        MeshName = AssetNames[0];
                        for (int32 i = 1; i < AssetNames.Num(); ++i) ExtraMeshNames.Add(AssetNames[i]);
                        break;
                    }
                }
            }
        }
    }

    // OpenHUTB 追加（2026-11-07）：打包版没有网格 CPU 数据时，PrepareMeshForMuJoCo 会跳过导出，
    // MeshName 可能为空、也可能仍是 XML 里的名字但对应 mesh 从未注册进 spec。
    // 只要 spec 里找不到这个 mesh，就退化成一个包围盒 geom：
    // 视觉仍由 UE 渲染真实网格，物理用盒子近似，保证打包版 mj_compile 不失败。
    const bool bMeshRegistered = !MeshName.IsEmpty() &&
        (mjs_findElement(Wrapper.Spec, mjOBJ_MESH, TCHAR_TO_UTF8(*MeshName)) != nullptr);
    if (Type == EMjGeomType::Mesh && !bMeshRegistered)
    {
        if (!MeshSourceSMC)
        {
            TArray<USceneComponent*> FallbackChildren;
            GetChildrenComponents(true, FallbackChildren);
            for (USceneComponent* Child : FallbackChildren)
            {
                if (UStaticMeshComponent* SMC = Cast<UStaticMeshComponent>(Child))
                {
                    MeshSourceSMC = SMC;
                    break;
                }
            }
        }

        FVector ExtentM(0.01, 0.01, 0.01);
        bool bHasExtent = false;
        if (MeshSourceSMC)
        {
            if (UStaticMesh* SourceMesh = MeshSourceSMC->GetStaticMesh())
            {
                // 用 SMC 相对 geom 的变换把网格局部包围盒转到 geom 局部空间。
                // 导入的 STL 网格常以关节原点建模，包围盒中心并不在原点
                // （例如膝盖/小腿网格整体在原点下方），所以同时保留尺寸与中心偏移。
                FTransform MeshRel = MeshSourceSMC->GetRelativeTransform();
                if (MeshSourceSMC->GetAttachParent() != this)
                {
                    MeshRel = MeshSourceSMC->GetComponentTransform().GetRelativeTransform(GetComponentTransform());
                }
                const FBox BoxGeom = SourceMesh->GetBoundingBox().TransformBy(MeshRel);
                const FVector LocalExtentM = BoxGeom.GetExtent() * 0.01; // cm -> m
                if (LocalExtentM.GetMin() > 1e-4 && LocalExtentM.GetMax() < 100.0)
                {
                    ExtentM = LocalExtentM;
                    FallbackBoxCenter = BoxGeom.GetCenter();
                    bHasFallbackBoxCenter = true;
                    bHasExtent = true;
                }
            }
        }

        Type = EMjGeomType::Box;
        bOverride_Type = true;
        Size = ExtentM;
        bOverride_Size = true;
        SizeParamsCount = 3;
        double CenterMj[3] = { 0, 0, 0 };
        MjUtils::UEToMjPosition(FallbackBoxCenter, CenterMj);
        UE_LOG(LogURLab, Warning,
            TEXT("[MjGeom] '%s' 网格 '%s' 未注册（打包版无 CPU 数据），退化为包围盒 extent=(%.3f, %.3f, %.3f) center=(%.3f, %.3f, %.3f) m%s"),
            *GetName(), *MeshName, ExtentM.X, ExtentM.Y, ExtentM.Z,
            CenterMj[0], CenterMj[1], CenterMj[2],
            bHasExtent ? TEXT("") : TEXT("（兜底尺寸）"));
        MeshName.Empty();
    }

    ExportTo(geom, SpecDef);

    // 来自复杂分解的额外网格名称
    // — hull 子几何体应该已经作为持久组件存在（由 DecomposeMesh 编辑器操作创建）。
    // 它们通过自己的 RegisterToSpec 调用来注册自己。
    // 如果我们有额外的网格但没有 hull 子几何体，就记录一个警告。
    if (ExtraMeshNames.Num() > 0)
    {
        UE_LOG(LogURLab, Warning, TEXT("[MjGeom] '%s' has %d extra mesh parts from complex decomposition. "
            "These should be persistent hull sub-geom components. Use 'Decompose Mesh' in the editor."),
            *GetName(), ExtraMeshNames.Num());
    }
}

void UMjGeom::SetGeomVisibility(bool bNewVisibility)
{
    TArray<USceneComponent*> Children;
    GetChildrenComponents(true, Children);
    
    for (USceneComponent* Child : Children)
    {
        if (UStaticMeshComponent* MeshComp = Cast<UStaticMeshComponent>(Child))
        {
            MeshComp->SetVisibility(bNewVisibility, false);
            MeshComp->bHiddenInGame = !bNewVisibility;
            
#if WITH_EDITOR
            MeshComp->Modify();
            MeshComp->MarkRenderStateDirty();
            MeshComp->RecreateRenderState_Concurrent();
#endif
        }
    }
}


#if WITH_EDITOR
// 将一个复杂的网格几何体分解为若干凸壳（hull），以用于更可靠的物理/碰撞表示
// （使用 CoACD 或导出后的外部分解工具）
void UMjGeom::DecomposeMesh()
{
    UE_LOG(LogURLab, Log, TEXT("[MjGeom] DecomposeMesh called on '%s'. Type=%d, bOverride_Type=%d"),
        *GetName(), (int)Type, (int)bOverride_Type);

    if (Type != EMjGeomType::Mesh)
    {
        UE_LOG(LogURLab, Warning, TEXT("[MjGeom] DecomposeMesh: '%s' is not a Mesh geom (Type=%d)."), *GetName(), (int)Type);
        return;
    }

    // 找到子级 StaticMeshComponent。
    // 在蓝图编辑器里，GetChildrenComponents() 对 SCS 模板不起作用
    // — 我们必须遍历 SCS 节点树。
    UStaticMeshComponent* SMC = nullptr;

    // 先试试运行时附加层级（适用于已放置的实例）
    TArray<USceneComponent*> Children;
    GetChildrenComponents(true, Children);
    for (USceneComponent* Child : Children)
    {
        if (UStaticMeshComponent* Found = Cast<UStaticMeshComponent>(Child))
        {
            SMC = Found;
            break;
        }
    }

    // 如果没找到，试试 SCS 节点树（蓝图编辑器的上下文）。
    // SCS 模板不会通过运行时层级附加，
    // 所以我们沿着外部链去找到蓝图及其 SCS 节点树。
    if (!SMC)
    {
        UBlueprint* BP = nullptr;

        // 沿着外链走去找蓝图
        for (UObject* Outer = GetOuter(); Outer; Outer = Outer->GetOuter())
        {
            if (UBlueprint* Found = Cast<UBlueprint>(Outer))
            {
                BP = Found;
                break;
            }
            if (UBlueprintGeneratedClass* BPGC = Cast<UBlueprintGeneratedClass>(Outer))
            {
                BP = Cast<UBlueprint>(BPGC->ClassGeneratedBy);
                break;
            }
        }

        if (BP && BP->SimpleConstructionScript)
        {
            USCS_Node* MyNode = nullptr;
            TArray<USCS_Node*> AllNodes = BP->SimpleConstructionScript->GetAllNodes();
            for (USCS_Node* Node : AllNodes)
            {
                if (Node->ComponentTemplate == this)
                {
                    MyNode = Node;
                    break;
                }
            }
            if (MyNode)
            {
                for (USCS_Node* ChildNode : MyNode->ChildNodes)
                {
                    if (UStaticMeshComponent* Found = Cast<UStaticMeshComponent>(ChildNode->ComponentTemplate))
                    {
                        SMC = Found;
                        break;
                    }
                }
                UE_LOG(LogURLab, Log, TEXT("[MjGeom] DecomposeMesh: SCS node '%s' has %d children. SMC found: %s"),
                    *MyNode->GetVariableName().ToString(), MyNode->ChildNodes.Num(),
                    SMC ? *SMC->GetName() : TEXT("none"));
            }
            else
            {
                UE_LOG(LogURLab, Warning, TEXT("[MjGeom] DecomposeMesh: Could not find SCS node for this component."));
            }
        }
        else
        {
            UE_LOG(LogURLab, Warning, TEXT("[MjGeom] DecomposeMesh: Could not find Blueprint. BP=%p"), BP);
        }
    }

    if (!SMC || !SMC->GetStaticMesh())
    {
        UE_LOG(LogURLab, Warning, TEXT("[MjGeom] DecomposeMesh: '%s' has no StaticMesh child."), *GetName());
        return;
    }

    UStaticMesh* Mesh = SMC->GetStaticMesh();
	UBodySetup* BodySetup = Mesh->BodySetup;
	if (!BodySetup || BodySetup->TriMeshes.Num() == 0)
	{
		UE_LOG(LogURLab, Warning, TEXT("[MjGeom] DecomposeMesh: '%s' has no collision geometry."), *GetName());
		return;
	}

    // 先移除任何现有的分解
    RemoveDecomposition();

    FScopedSlowTask SlowTask(2.f, NSLOCTEXT("URLab", "DecomposingMesh", "Running CoACD mesh decomposition..."));
    SlowTask.MakeDialog(/*bShowCancelButton=*/false);

    SlowTask.EnterProgressFrame(1.f, NSLOCTEXT("URLab", "DecompStep1", "Decomposing mesh with CoACD..."));

    // 导出并分解
    FString AssetName = Mesh->GetName();
    FString OwnerDir = GetOwner() ? GetOwner()->GetClass()->GetName() : TEXT("Shared");
    FString FilePath = FString::Printf(TEXT("%s/URLab/ConvertedMeshes/%s/Complex_%s.obj"),
        *FPaths::ProjectSavedDir(), *OwnerDir, *AssetName);
    FString FullFilePath = FPaths::ConvertRelativePathToFull(FilePath);

    const int32 GeometryIndex = 0;
	// auto& TriGeom = BodySetup->TriMeshGeometries[GeometryIndex];
    // 从 UBodySetup 的碰撞三角网格集合中取得索引为 GeometryIndex 的三角形几何描述的引用（也就是代表碰撞网格的数据结构）
	auto& TriGeom = BodySetup->TriMeshes[GeometryIndex];
	// auto& Vertices = TriGeom->GetReference()->Particles().X();
	// auto& Vertices = TriGeom.GetReference()->Particles().X();

	int MeshCount = 0;
	IO::DeleteMeshCache(FullFilePath, true);

	// if (TriGeom.GetReference()->Elements().RequiresLargeIndices())
	// {
	// 	const auto& Indices = TriGeom.GetReference()->Elements().GetLargeIndexBuffer();
	// 	MeshCount = MeshUtils::SaveMesh(FullFilePath, Vertices, Indices, true, CoACDThreshold);
	// 	{
	// 		FString Hash = IO::ComputeMeshHash(Vertices, Indices) + FString::Printf(TEXT("_complex_%.4f"), CoACDThreshold);
	// 		IO::SaveMeshHash(FullFilePath, Hash);
	// 	}
	// }
	// else
	// {
	// 	const auto& Indices = TriGeom.GetReference()->Elements().GetSmallIndexBuffer();
	// 	MeshCount = MeshUtils::SaveMesh(FullFilePath, Vertices, Indices, true, CoACDThreshold);
	// 	{
	// 		FString Hash = IO::ComputeMeshHash(Vertices, Indices) + FString::Printf(TEXT("_complex_%.4f"), CoACDThreshold);
	// 		IO::SaveMeshHash(FullFilePath, Hash);
	// 	}
	// }

	if (MeshCount == 0)
	{
		UE_LOG(LogURLab, Error, TEXT("[MjGeom] DecomposeMesh: CoACD produced 0 hulls for '%s'."), *GetName());
		return;
	}

	SlowTask.EnterProgressFrame(
	    1.f, FText::Format(NSLOCTEXT("URLab", "DecompStep2", "Creating {0} hull components..."), FText::AsNumber(MeshCount)));

	// Create hull sub-geom components.
	// In the BP editor we must create SCS nodes; at runtime we use instance components.
	UBlueprint* BP = nullptr;
	USCS_Node* MyNode = nullptr;
	for (UObject* Outer = GetOuter(); Outer; Outer = Outer->GetOuter())
	{
		if (UBlueprint* Found = Cast<UBlueprint>(Outer))
		{
			BP = Found;
			break;
		}
		if (UBlueprintGeneratedClass* BPGC = Cast<UBlueprintGeneratedClass>(Outer))
		{
			BP = Cast<UBlueprint>(BPGC->ClassGeneratedBy);
			break;
		}
	}
	if (BP && BP->SimpleConstructionScript)
	{
		for (USCS_Node* Node : BP->SimpleConstructionScript->GetAllNodes())
		{
			if (Node->ComponentTemplate == this)
			{
				MyNode = Node;
				break;
			}
		}
	}

	// Find the parent node (hull siblings go under the same parent as this geom)
	USCS_Node* ParentNode = nullptr;
	if (MyNode && BP)
	{
		for (USCS_Node* Node : BP->SimpleConstructionScript->GetAllNodes())
		{
			if (Node->ChildNodes.Contains(MyNode))
			{
				ParentNode = Node;
				break;
			}
		}
	}

	// Runtime fallback
	USceneComponent* ParentComp = GetAttachParent();
	bool bIsSCSContext = (MyNode != nullptr && ParentNode != nullptr);

	if (!bIsSCSContext && !ParentComp)
	{
		UE_LOG(LogURLab, Error, TEXT("[MjGeom] DecomposeMesh: '%s' has no parent to attach hulls to."), *GetName());
		return;
	}

	if (BP)
		BP->Modify(); // UE undo for Blueprint

	for (int32 i = 0; i < MeshCount; ++i)
	{
		FString HullNameStr = FString::Printf(TEXT("%s_hull_%d"), *GetName(), i);

		UMjGeom* Hull = nullptr;

		if (bIsSCSContext)
		{
			// Blueprint editor: create an SCS node
			USCS_Node* HullNode = BP->SimpleConstructionScript->CreateNode(UMjGeom::StaticClass(), *HullNameStr);
			Hull = Cast<UMjGeom>(HullNode->ComponentTemplate);
			ParentNode->AddChildNode(HullNode);
		}
		else
		{
			// Runtime: create instance component
			Hull = NewObject<UMjGeom>(GetOwner(), UMjGeom::StaticClass(),
			                          MakeUniqueObjectName(GetOwner(), UMjGeom::StaticClass(), *HullNameStr));
			Hull->CreationMethod = EComponentCreationMethod::Instance;
			GetOwner()->AddInstanceComponent(Hull);
			Hull->RegisterComponent();
			Hull->AttachToComponent(ParentComp, FAttachmentTransformRules::KeepRelativeTransform);
		}

		if (!Hull)
			continue;

		Hull->bIsDecomposedHull = true;
		Hull->bOverride_Type = true;
		Hull->Type = EMjGeomType::Mesh;
		Hull->MeshName = FString::Printf(TEXT("%s_%d"), *AssetName, i);
		Hull->MjName = FString::Printf(TEXT("%s_hull_%d"), *(MjName.IsEmpty() ? GetName() : MjName), i);

		// Copy physics properties from source geom
		Hull->Friction = Friction;
		Hull->bOverride_Friction = bOverride_Friction;
		Hull->SolRef = SolRef;
		Hull->bOverride_SolRef = bOverride_SolRef;
		Hull->SolImp = SolImp;
		Hull->bOverride_SolImp = bOverride_SolImp;
		Hull->Density = Density;
		Hull->bOverride_Density = bOverride_Density;
		Hull->Mass = Mass;
		Hull->bOverride_Mass = bOverride_Mass;
		Hull->Margin = Margin;
		Hull->bOverride_Margin = bOverride_Margin;
		Hull->Gap = Gap;
		Hull->bOverride_Gap = bOverride_Gap;
		Hull->Condim = Condim;
		Hull->bOverride_Condim = bOverride_Condim;
		Hull->Contype = Contype;
		Hull->bOverride_Contype = bOverride_Contype;
		Hull->Conaffinity = Conaffinity;
		Hull->bOverride_Conaffinity = bOverride_Conaffinity;
		Hull->Priority = Priority;
		Hull->bOverride_Priority = bOverride_Priority;
		Hull->Group = 3;
		Hull->bOverride_Group = true;
		Hull->Rgba = Rgba;
		Hull->bOverride_Rgba = bOverride_Rgba;
		Hull->MjClassName = MjClassName;

		// Import the OBJ file as a UStaticMesh asset for editor visualization
		FString SubObjPath = FString::Printf(TEXT("%s/URLab/ConvertedMeshes/%s/Complex_%s_sub_%d.obj"), *FPaths::ProjectSavedDir(),
		                                     *OwnerDir, *AssetName, i);
		FString SubObjFullPath = FPaths::ConvertRelativePathToFull(SubObjPath);

		if (FPaths::FileExists(SubObjFullPath))
		{
			// Use articulation name as subfolder for organization
			FString ArticName = GetOwner() ? GetOwner()->GetName() : TEXT("Unknown");
			FString DestPath = FString::Printf(TEXT("/Game/URLab/DecomposedMeshes/%s"), *ArticName);

			UAutomatedAssetImportData* ImportData = NewObject<UAutomatedAssetImportData>();
			ImportData->Filenames.Add(SubObjFullPath);
			ImportData->DestinationPath = DestPath;
			ImportData->bReplaceExisting = true;
			ImportData->bSkipReadOnly = true;

			IAssetTools& AssetTools = FModuleManager::LoadModuleChecked<FAssetToolsModule>("AssetTools").Get();
			TArray<UObject*> ImportedAssets = AssetTools.ImportAssetsAutomated(ImportData);

			UStaticMesh* ImportedMesh = nullptr;
			for (UObject* Asset : ImportedAssets)
			{
				if (UStaticMesh* SM = Cast<UStaticMesh>(Asset))
				{
					ImportedMesh = SM;
					break;
				}
			}

			if (ImportedMesh)
			{
				// Create a child StaticMeshComponent on the hull for visualization
				FString SMCName = FString::Printf(TEXT("%s_vis"), *HullNameStr);

				if (bIsSCSContext && BP)
				{
					USCS_Node* HullNode = nullptr;
					// Find the hull's SCS node we just created
					for (USCS_Node* Node : BP->SimpleConstructionScript->GetAllNodes())
					{
						if (Node->ComponentTemplate == Hull)
						{
							HullNode = Node;
							break;
						}
					}
					if (HullNode)
					{
						USCS_Node* SMCNode = BP->SimpleConstructionScript->CreateNode(UStaticMeshComponent::StaticClass(), *SMCName);
						UStaticMeshComponent* VisMesh = Cast<UStaticMeshComponent>(SMCNode->ComponentTemplate);
						if (VisMesh)
						{
							VisMesh->SetStaticMesh(ImportedMesh);
							VisMesh->SetRelativeScale3D(FVector(100.0f)); // OBJ is in meters, UE in cm
						}
						HullNode->AddChildNode(SMCNode);
					}
				}
				else
				{
					UStaticMeshComponent* VisMesh = NewObject<UStaticMeshComponent>(GetOwner(), *SMCName);
					VisMesh->SetStaticMesh(ImportedMesh);
					VisMesh->SetRelativeScale3D(FVector(100.0f));
					VisMesh->CreationMethod = EComponentCreationMethod::Instance;
					GetOwner()->AddInstanceComponent(VisMesh);
					VisMesh->RegisterComponent();
					VisMesh->AttachToComponent(Hull, FAttachmentTransformRules::KeepRelativeTransform);
				}

				UE_LOG(LogURLab, Log, TEXT("[MjGeom] Imported hull mesh '%s' for visualization"), *ImportedMesh->GetName());
			}
		}

		UE_LOG(LogURLab, Log, TEXT("[MjGeom] Created hull '%s' (mesh: %s)"), *Hull->GetName(), *Hull->MeshName);
	}

	if (BP)
	{
		FBlueprintEditorUtils::MarkBlueprintAsStructurallyModified(BP);
	}

	// Disable source geom
	bDisabledByDecomposition = true;

	UE_LOG(LogURLab, Log, TEXT("[MjGeom] Decomposed '%s' into %d hull sub-geoms."), *GetName(), MeshCount);
}

void UMjGeom::RemoveDecomposition()
{
    FString SourceName = MjName.IsEmpty() ? GetName() : MjName;
    int32 Removed = 0;

    // 先尝试 SCS 路径（蓝图编辑器）
    UBlueprint* BP = nullptr;
    for (UObject* Outer = GetOuter(); Outer; Outer = Outer->GetOuter())
    {
        if (UBlueprint* Found = Cast<UBlueprint>(Outer)) { BP = Found; break; }
        if (UBlueprintGeneratedClass* BPGC = Cast<UBlueprintGeneratedClass>(Outer))
        { BP = Cast<UBlueprint>(BPGC->ClassGeneratedBy); break; }
    }

    if (BP && BP->SimpleConstructionScript)
    {
        BP->Modify();
        TArray<USCS_Node*> AllNodes = BP->SimpleConstructionScript->GetAllNodes();
        TArray<USCS_Node*> NodesToRemove;

        for (USCS_Node* Node : AllNodes)
        {
            UMjGeom* Geom = Cast<UMjGeom>(Node->ComponentTemplate);
            if (Geom && Geom != this && Geom->bIsDecomposedHull)
            {
                if (Geom->MjName.StartsWith(SourceName + TEXT("_hull_")))
                {
                    NodesToRemove.Add(Node);
                }
            }
        }

        for (USCS_Node* Node : NodesToRemove)
        {
            BP->SimpleConstructionScript->RemoveNode(Node);
            Removed++;
        }

        if (Removed > 0)
        {
            FBlueprintEditorUtils::MarkBlueprintAsStructurallyModified(BP);
        }
    }
    else if (GetOwner())
    {
        // TRuntime 路径：销毁实例组件
        TArray<UMjGeom*> AllGeoms;
        GetOwner()->GetComponents<UMjGeom>(AllGeoms);

        for (UMjGeom* Geom : AllGeoms)
        {
            if (Geom == this) continue;
            if (!Geom->bIsDecomposedHull) continue;
            if (Geom->MjName.StartsWith(SourceName + TEXT("_hull_")))
            {
                Geom->DestroyComponent();
                Removed++;
            }
        }
    }

    bDisabledByDecomposition = false;
    UE_LOG(LogURLab, Log, TEXT("[MjGeom] Removed %d hull sub-geoms for '%s'. Source geom re-enabled."), Removed, *GetName());
}
#else
void UMjGeom::DecomposeMesh() {}
void UMjGeom::RemoveDecomposition() {}
#endif

#if WITH_EDITOR
TArray<FString> UMjGeom::GetDefaultClassOptions() const
{
    return GetSiblingComponentOptions(this, UMjDefault::StaticClass(), true);
}
#endif
