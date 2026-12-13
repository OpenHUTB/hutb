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

#include "MuJoCo/Components/Controllers/MjPDController.h"
#include "MuJoCo/Components/Actuators/MjActuator.h"
#include "Utils/URLabLogging.h"

namespace
{
	/**
	 * 从编译后的模型中解析某个已绑定执行器的关节空间力矩限幅。
	 * 取 MuJoCo 自身会施加的最紧物理限幅：
	 *   1. 关节级执行器力限幅（jnt_actfrcrange，本身就是关节空间）
	 *   2. 执行器级力限幅（actuator_forcerange，执行器空间，位于 gear 之前）
	 *   3. 直接力执行器的控制范围（ctrl 空间，位于 gain 和 gear 之前）
	 *
	 * MuJoCo 先按执行器增益把 ctrl 换算为执行器力，再按 gear[0]
	 * 把执行器力换算为关节力：
	 *   actuator_force = gain * ctrl           （受 actuator_forcerange 限幅）
	 *   joint force    = gear * actuator_force （受 jnt_actfrcrange 限幅）
	 * PD 律工作在关节空间，因此每个分支都换算成关节力矩。
	 * 模型未声明任何限幅时（例如测试模型）回退到 DefaultLimit。
	 */
	float ResolveModelTorqueLimit(const mjModel* m, const FActuatorBinding& Binding, float DefaultLimit)
	{
		if (!m || Binding.ActuatorMjID < 0 || Binding.ActuatorMjID >= m->nu)
		{
			return DefaultLimit;
		}

		const int32 ActId = Binding.ActuatorMjID;
		const int32 JointId = m->actuator_trnid[ActId * 2];

		// ctrl -> 执行器力的缩放系数。只有固定增益执行器能化简为单个
		// 标量；自动创建也只接受固定增益执行器。无法确定时回退为 1。
		double Gain = 1.0;
		if (m->actuator_gaintype[ActId] == mjGAIN_FIXED)
		{
			const double FixedGain = FMath::Abs(m->actuator_gainprm[ActId * mjNGAIN]);
			if (FixedGain > 1e-9) Gain = FixedGain;
		}

		const double GearAbs = FMath::Abs(m->actuator_gear[ActId * 6]);
		const double GearScale = GearAbs > 1e-9 ? GearAbs : 1.0;
		const double CtrlToJointForce = GearScale * Gain;

		float Limit = 0.0f;
		auto Consider = [&Limit](double Lo, double Hi)
		{
			const float Candidate = (float)FMath::Max(FMath::Abs(Lo), FMath::Abs(Hi));
			if (Candidate > 0.0f && (Limit <= 0.0f || Candidate < Limit))
			{
				Limit = Candidate;
			}
		};

		// 1) 驱动关节上允许的总执行器力（关节空间）。
		if (JointId >= 0 && JointId < m->njnt && m->jnt_actfrclimited[JointId])
		{
			Consider(m->jnt_actfrcrange[JointId * 2],
			         m->jnt_actfrcrange[JointId * 2 + 1]);
		}

		// 2) 执行器级力限幅（执行器空间）：关节力 = gear * 力。
		if (m->actuator_forcelimited[ActId])
		{
			Consider(m->actuator_forcerange[ActId * 2] * GearScale,
			         m->actuator_forcerange[ActId * 2 + 1] * GearScale);
		}

		// 3) 控制范围（ctrl 空间）：关节力 = gear * gain * ctrl。
		if (m->actuator_ctrllimited[ActId] && m->actuator_biastype[ActId] == mjBIAS_NONE)
		{
			Consider(m->actuator_ctrlrange[ActId * 2] * CtrlToJointForce,
			         m->actuator_ctrlrange[ActId * 2 + 1] * CtrlToJointForce);
		}

		return Limit > 0.0f ? Limit : DefaultLimit;
	}
}

UMjPDController::UMjPDController()
{
}

void UMjPDController::Bind(mjModel* m, mjData* d, const TMap<int32, UMjActuator*>& ActuatorIdMap)
{
	Super::Bind(m, d, ActuatorIdMap);

	// 若未预先配置，把增益数组初始化为默认值。
	// 力矩限幅按执行器从编译后的模型推导，确保自动创建的控制器
	// 下达的力矩不会超过机器人允许的范围。
	int32 N = Bindings.Num();
	if (Kp.Num() != N) { Kp.SetNum(N); for (auto& v : Kp) v = DefaultKp; }
	if (Kv.Num() != N) { Kv.SetNum(N); for (auto& v : Kv) v = DefaultKv; }

	// 只有运行时自动创建的控制器才采用模型限幅；手工添加的控制器
	// 保持 DefaultTorqueLimit 上限。如果模型限幅在重新编译后发生变化，
	// 就重新推导；但若这些值已被用户或 SetGains 显式修改过，
	// 则以显式值为准。
	const bool bRefreshLimits = (TorqueLimits.Num() != N) ||
		(bAutoCreated && TorqueLimits == LastDerivedTorqueLimits);
	if (bRefreshLimits)
	{
		TorqueLimits.SetNum(N);
		for (int32 i = 0; i < N; ++i)
		{
			TorqueLimits[i] = bAutoCreated
				? ResolveModelTorqueLimit(m, Bindings[i], DefaultTorqueLimit)
				: DefaultTorqueLimit;
		}
		if (bAutoCreated)
		{
			LastDerivedTorqueLimits = TorqueLimits;
		}
	}

	UE_LOG(LogURLab, Log, TEXT("[PDController] Bound %d actuators with Kp[0]=%.2f, Kv[0]=%.2f, TorqueLimit[0]=%.1f"),
		N, N > 0 ? Kp[0] : 0.f, N > 0 ? Kv[0] : 0.f, N > 0 ? TorqueLimits[0] : 0.f);
}

void UMjPDController::SeedTargetsFromInitialPose(const mjModel* Model)
{
	if (!Model || bTargetsSeeded) return;

	for (const FActuatorBinding& B : Bindings)
	{
		if (!B.Component || B.QposAddr < 0 || B.QposAddr >= Model->nq) continue;

		// qpos0 是 MJCF 的参考姿态（关节的 `ref`）；它等于机器人出生时的姿态，
		// 关节角不一定全为 0。
		const float Initial = (float)Model->qpos0[B.QposAddr];
		B.Component->SetControl(Initial);        // UI 控制源
		B.Component->SetNetworkControl(Initial); // ZMQ 控制源
	}
	bTargetsSeeded = true;

	UE_LOG(LogURLab, Log, TEXT("[PDController] Seeded %d position targets from qpos0"), Bindings.Num());
}

void UMjPDController::ComputeAndApply(mjModel* m, mjData* d, uint8 Source)
{
	if (!bIsBound) return;

	for (int32 i = 0; i < Bindings.Num(); ++i)
	{
		const FActuatorBinding& B = Bindings[i];

		// 从 ZMQ 或 UI 获取期望的位置目标
		float Target = B.Component->ResolveDesiredControl(Source);

		// 把目标限幅到关节范围（与 position 执行器的 ctrlrange 行为一致）
		int32 JntId = m->actuator_trnid[B.ActuatorMjID * 2];
		if (JntId >= 0 && JntId < m->njnt && m->jnt_limited[JntId])
		{
			float Lo = (float)m->jnt_range[JntId * 2];
			float Hi = (float)m->jnt_range[JntId * 2 + 1];
			Target = FMath::Clamp(Target, Lo, Hi);
		}

		// 读取实时关节状态
		float Pos = (float)d->qpos[B.QposAddr];
		float Vel = (float)d->qvel[B.QvelAddr];

		// PD 控制律：torque = Kp * (target - pos) - Kv * vel
		float kp = (i < Kp.Num()) ? Kp[i] : DefaultKp;
		float kv = (i < Kv.Num()) ? Kv[i] : DefaultKv;
		float limit = (i < TorqueLimits.Num()) ? TorqueLimits[i] : DefaultTorqueLimit;

		float Torque = kp * (Target - Pos) - kv * Vel;
		Torque = FMath::Clamp(Torque, -limit, limit);

		// Torque 是关节空间的值；把它换算成执行器的 ctrl 单位。
		// MuJoCo 中 actuator_force = gain * ctrl，joint_force = gear * actuator_force，
		// 所以 ctrl = torque / (gear * gain)。这样 Kp/Kv 始终以关节空间为单位，
		// 负 gear 也能正确地反转 ctrl 的符号。
		double Gain = 1.0;
		if (m->actuator_gaintype[B.ActuatorMjID] == mjGAIN_FIXED)
		{
			const double FixedGain = m->actuator_gainprm[B.ActuatorMjID * mjNGAIN];
			if (FMath::Abs(FixedGain) > 1e-9) Gain = FixedGain;
		}
		const double CtrlToJointForce = m->actuator_gear[B.ActuatorMjID * 6] * Gain;

		d->ctrl[B.ActuatorMjID] = (FMath::Abs(CtrlToJointForce) > 1e-9)
			? (mjtNum)(Torque / CtrlToJointForce)
			: 0.0;
	}
}

void UMjPDController::SetGains(const TArray<float>& NewKp, const TArray<float>& NewKv, const TArray<float>& NewTorqueLimits)
{
	if (NewKp.Num() > 0) Kp = NewKp;
	if (NewKv.Num() > 0) Kv = NewKv;
	if (NewTorqueLimits.Num() > 0) TorqueLimits = NewTorqueLimits;
}
