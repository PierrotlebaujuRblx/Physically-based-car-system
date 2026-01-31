--[[
This module is used to handle vehicul physics mainly cars but also any other vehiculs with wheels

It has one dependancy which is ImGizmo (https://devforum.roblox.com/t/ceive-imgizmo-a-debug-gizmo-library/2470790)

It is ran on both client and server side

it is probably the last version that will only be used as a showcase of what i can do it is not meant to be perfectly optimised or to be game ready.
the only point of this is to show i can create realistic physic entity.

slight modification made since i want to update the system to take into account engine rpm ect 
probably gonna be outdated really soon
]]
-- Services and requirings
local ReplicatedStorage = game:GetService("ReplicatedStorage") 
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")

local Gizmo = require(script.Gizmo) -- A library can be found on the devforum just by typing gizmo

-- The required config of the car(or other vehicul) made the comments here cleaner because it is really the backbone of the system
export type VehicleConfig = {
	-- Suspension
	SuspensionStiffness: number;      -- Spring force factor
	SuspensionDamper: number;         -- Dampening force factor
	SuspensionMaxLength: number;      -- Maximum extension length
	SuspensionRestLength: number;     -- Zero-force length (natural length)
	SuspensionSmoothing: number;      -- Visual smoothing for wheel drop

	-- Steering
	SteerAngle: number;               -- Maximum wheel steer angle (degrees)
	SteerSpeed: number;               -- How fast steering responds

	-- Tires
	WheelFriction: number;            -- Tire friction coefficient
	MaxGrip: number;                  -- Maximum combined tire force before slip

	-- Engine
	EngineIdleRPM: number;            -- Idle speed
	EngineRedlineRPM: number;         -- Maximum RPM
	EnginePeakTorqueRPM: number;      -- Where peak torque occurs
	EngineMaxTorque: number;          -- Peak torque value
	EngineCurveSharpness: number;     -- How peaky the torque curve is (lower = flatter)
	EngineInertia: number;            -- Resistance to RPM change (lower = revs faster)
	EngineFrictionCoefficient: number;-- Parasitic losses (scales with RPM²)

	-- Transmission
	GearRatios: {number};             -- Gear ratios (1st through 5th, etc.)
	FinalDriveRatio: number;          -- Differential ratio
	ClutchStiffness: number;          -- How hard clutch locks RPMs together
	WheelInertia: number;             -- Rotational inertia of wheels + drivetrain
	ShiftUpRPM: number;               -- Auto upshift point
	ShiftDownRPM: number;             -- Auto downshift point
	ShiftTime: number;                -- Time to complete shift (seconds)

	-- Performance
	Acceleration: number;             -- Throttle response smoothing
	MaxSpeed: number;                 -- Top speed (now limited by gearing + RPM)
}

local module = {}

module.initiated = false -- to avoid duplicates

module.Cars = {} -- to handle every car with a single Stepped

--[[
Ensure the vehicul is valid
]]
function module.IsCarValid(Car:Model) 
	local Valid = true
	Valid = Car:FindFirstChildOfClass("VehicleSeat") and Valid 
	Valid = Car:FindFirstChild("Chassis") and Valid 
	Valid = Car:FindFirstChild("AnimationData") and Valid 
	Valid = Car:FindFirstChild("AnimationData"):FindFirstChild("SmoothSteer") and Valid 
	Valid = Car:FindFirstChild("AnimationData"):FindFirstChild("SmoothThrottle") and Valid 
	Valid = Car:FindFirstChild("AnimationData"):FindFirstChild("SlipAngle") and Valid 
	Valid = Car:FindFirstChild("Wheels") and Valid 
	Valid = Car:FindFirstChild("Config") and Car:FindFirstChild("Config"):IsA("ModuleScript") and Valid 
	return Valid
end

--[[
Calculate engine torque based on RPM and throttle using a parameterized curve
]]
local function CalculateEngineTorque(EngineRPM:number, ThrottleInput:number, Config:VehicleConfig) -- not added yet
	local rpm = math.clamp(EngineRPM, Config.EngineIdleRPM, Config.EngineRedlineRPM)

	-- normalized position in RPM range
	local t = (rpm - Config.EngineIdleRPM) / (Config.EngineRedlineRPM - Config.EngineIdleRPM)

	-- torque curve shape
	local peakT = (Config.EnginePeakTorqueRPM - Config.EngineIdleRPM) / (Config.EngineRedlineRPM - Config.EngineIdleRPM)
	local curveValue = math.exp(-Config.EngineCurveSharpness * (t - peakT)^2)

	-- apply throttle
	local torque = Config.EngineMaxTorque * curveValue * ThrottleInput

	return torque
end

--[[
Update engine RPM based on torque inputs and inertia
]]
local function UpdateEngineRPM(CurrentRPM:number, ThrottleTorque:number, EngineFriction:number, ClutchDrag:number, Config:VehicleConfig, delta:number) -- same
	local netTorque = ThrottleTorque - EngineFriction - ClutchDrag
	local angularAccel = netTorque / Config.EngineInertia
	local newRPM = CurrentRPM + (angularAccel * delta * 60 / (2 * math.pi)) -- convert to RPM

	return math.clamp(newRPM, 0, Config.EngineRedlineRPM)
end

--[[
Calculate clutch torque transfer between engine and wheels
]]
local function CalculateClutchTorque(EngineRPM:number, WheelAngularVel:number, GearRatio:number, ClutchEngagement:number, Config:VehicleConfig) -- same again
	local rpmDifference = EngineRPM - (WheelAngularVel * 60 / (2 * math.pi) * GearRatio)
	local clutchTorque = rpmDifference * Config.ClutchStiffness * ClutchEngagement

	return clutchTorque
end

--[[
Calculate suspension forces spring and damper
]]
local function CalculateSuspensionForce(Offset:number, DampingVelocity:number, SpringUpVector:Vector3, Config:VehicleConfig)
	local springForce = SpringUpVector * Offset * Config.SuspensionStiffness -- Spring force hook's law 
	local damperForce = SpringUpVector * DampingVelocity * Config.SuspensionDamper -- Damper force really do i need to explain?

	return springForce - damperForce -- yes.
end

--[[
Calculate tire forces with friction circle
]]
local function CalculateTireForces(LocalVelocity:Vector3, Throttle:number, h:number, SmoothThrottle:number, Config:VehicleConfig)
	local ForwardVel = LocalVelocity.Z -- forward velocity (why am i explaining ANY of that?)
	local ZForce = math.lerp(ForwardVel * Config.WheelFriction, Throttle * h, SmoothThrottle) -- ZForce gonna get replaced soon as the type suggests

	local RightVel = LocalVelocity.X -- ok really ima stop explaining theses you get it
	local XForce = -RightVel * Config.WheelFriction 

	local Drifting = 1 -- base value

	local combined = math.sqrt(ZForce^2 + XForce^2) -- pythagore we dont see you enough
	if combined > Config.MaxGrip then -- if it exceeds
		local scale = Config.MaxGrip / combined -- how much it exceeds it i dont think i need to explain more for the next 3
		ZForce *= scale 
		XForce *= scale 
		Drifting = scale
	end

	return ZForce, XForce, Drifting
end

--[[
Update wheel visual position and rotation
]]
local function UpdateWheelTransform(Wheel:Instance, AnimationOffset:number, WheelRotation:number, SmoothSteer:number, Config:VehicleConfig)
	local isFrontWheel = string.sub(Wheel.Name, 1, 1) == "F" -- Naming convention for the wheels just feel like it make the most sense
	local isLeftWheel = string.sub(Wheel.Name, 2, 2) == "L"

	Wheel.Weld.Transform = ( -- so the xyz i am refferring to is compared to the car while each wheel has its own cframe it is why it feel inconsistent
		CFrame.new(Vector3.yAxis * -AnimationOffset) -- wheel position
			* (isFrontWheel and CFrame.Angles(0, math.rad(-Config.SteerAngle * SmoothSteer), 0) or CFrame.identity) -- CFrame.identity as a little optimisation and the steering
			* CFrame.Angles(WheelRotation * (isLeftWheel and -1 or 1), 0, 0) -- wheel rotation y + isLeftWheel to correct it
	)
end

--[[
The main function of the module

Its tasks:
-- Suspension simulation
-- Tire grip simulation
-- Set Animation Data for other needs
-- Basic wheel animation and replication

]]
function module.HandleCar(Car:Model)
	if not module.IsCarValid(Car) then return end
	local data = {} -- the beginning of an OOP system i dont think ill work on this again and this is why it isnt complete
	data.Car = Car
	data.Chassis = Car.Chassis

	local Chassis:Part = data.Chassis
	local Seat = Car:FindFirstChildOfClass("VehicleSeat")

	local Player = Players.LocalPlayer

	--[[
	Debug Car flip keybind
	]]
	if RunService:IsClient() then
		local RCool = true -- cooldown
		UserInputService.InputBegan:Connect(function(input)
			if Seat.Occupant == Player.Character:FindFirstChildOfClass("Humanoid") and input.KeyCode == Enum.KeyCode.R and RCool then
				RCool = false
				local BodyGyro = Seat.BodyGyro -- pre made in every car
				BodyGyro.MaxTorque = Vector3.new(4000000,0,4000000) -- flip the car
				task.wait(3)
				BodyGyro.MaxTorque = Vector3.zero
				RCool = true
			end
		end)
	end

	-- Animation Data
	local SmoothSteer = 0 
	local SmoothThrottle = 0
	local LDirection = 1 

	local LOffset = {} -- got unused but i have plans to reimplement it later
	local LRotation = {} -- rotation of each wheel because aproximations were looking pretty bad

	--[[
	Setup the car tires
	(Attachments Forces and the Trail)
	]]
	for i,v in Car.Wheels:GetChildren() do -- setting up every wheel
		-- Animation Data

		LOffset[v.Name]= 0
		LRotation[v.Name]=0

		-- Physic stuff

		local Att = Instance.new("Attachment")
		Att.Visible = true
		local Force = Instance.new("VectorForce")

		Force.Attachment0 = Att
		Force.RelativeTo = Enum.ActuatorRelativeTo.World
		Force.Force = Vector3.zero

		Att.Parent = v.Hitbox
		Force.Parent = v.Hitbox

		-- Drift trail

		local AttS1 = Instance.new("Attachment")
		AttS1.Position = Vector3.xAxis*v.Hitbox.Size.X
		AttS1.Parent=Att

		local AttS2 = Instance.new("Attachment")
		AttS2.Position = -Vector3.xAxis*v.Hitbox.Size.X
		AttS2.Parent=Att

		local Trail = script.Trail:Clone()
		Trail.Attachment0 = AttS1
		Trail.Attachment1 = AttS2
		Trail.Parent = Att
	end

	local Config:VehicleConfig = require(Car:FindFirstChild("Config"))

	local RayParams = RaycastParams.new() -- small optimisation so it isnt called multiple time

	-- Main loop
	function data.run(delta)
		if not Chassis then warn("Out of renderDistance") return end

		local WN:number = #Car.Wheels:GetChildren() -- WheelNumber
		WN = (WN==0 and 1 or WN) -- if the player is out of render distance of wheels but not the car

		local Smoother = math.exp(-Config.SuspensionSmoothing*delta) -- i could have used delta but i prefer the feel of this one

		if RunService:IsServer() then
			Seat:SetNetworkOwner(Seat.Occupant and Players:GetPlayerFromCharacter(Seat.Occupant.Parent) or nil) -- does this need an explanation? and yes i know this can be exploited if a cheater is using a car to edit its pos and such
		end

		RayParams.FilterDescendantsInstances = {Car,workspace.Characters} -- the workspace.Characters is needed because roblox characters are really finnicky and could well jump from place to place really quickly and make the car jump

		if Chassis.Position~=Chassis.Position then  -- NaN check if this happen then the player got in the void or got to the floating point zone
			warn("Something very wrong hapened resetting position") -- you can actually see that in the console if it happens saved me a lot of time wondering if i pressed jump
			Car:PivotTo(CFrame.new(Vector3.yAxis*100))
			Seat:Sit(nil) -- get the player out of the car
		end

		-- updating smooth values and the car animation data
		SmoothSteer = math.abs(Seat.SteerFloat-SmoothSteer)<=delta*Config.SteerSpeed and Seat.SteerFloat or SmoothSteer+math.sign(Seat.SteerFloat-SmoothSteer)*delta*Config.SteerSpeed -- Steering smoothing
		SmoothThrottle = math.abs(math.abs(Seat.ThrottleFloat)-SmoothThrottle)*Config.Acceleration<=delta and math.abs(Seat.ThrottleFloat) or SmoothThrottle+math.sign(math.abs(Seat.ThrottleFloat)-SmoothThrottle)*delta*Config.Acceleration -- This is actually the acceleration of the car

		if RunService:IsClient() then -- Since not all cars have animations its run in a seperate module
			Car.AnimationData.SmoothSteer.Value = SmoothSteer
			Car.AnimationData.SmoothThrottle.Value = SmoothThrottle 
			Car.AnimationData.SlipAngle.Value = 0 -- Reset
		end

		for i,Wheel in Car.Wheels:GetChildren() do
			if not Wheel:FindFirstChild("Hitbox") then continue end
			local Part:BasePart = Wheel.Hitbox -- Part is shorter than Hitbox

			local MaxWheelAnimSize = math.min(Config.SuspensionRestLength,Config.SuspensionMaxLength) -- The two are possible so the minimum on is the right one

			if Part.CFrame.UpVector*-Config.SuspensionMaxLength~=Part.CFrame.UpVector*-Config.SuspensionMaxLength or Wheel.Weld.CurrentAngle~=Wheel.Weld.CurrentAngle then -- NaN check if this happen then the player got in the void or got to the floating point zone
				Wheel.Weld.Transform = CFrame.identity -- trying to fix the wheel if possible
			end

			local result = workspace:Shapecast(Part,Part.CFrame.UpVector*-math.clamp(Config.SuspensionMaxLength,1,100),RayParams) -- this could be replaced by a raycast for better optimisation buuuut i like my perfect hitbox 

			local AnimationOffset
			if result and result.Position then
				AnimationOffset = math.clamp(math.min(math.lerp(LOffset[Wheel.Name],result.Distance+.3,Smoother),result.Distance),0,result.Distance) -- Smoothing the wheel height
			else
				if RunService:IsClient() then
					Part.Attachment:FindFirstChildOfClass("Trail").Enabled = false -- imagine forgetting this could not be me
					AnimationOffset = math.lerp(LOffset[Wheel.Name],MaxWheelAnimSize,Smoother) -- Smoothing the wheel height
					LRotation[Wheel.Name]+=(Config.MaxSpeed*SmoothThrottle*Seat.ThrottleFloat)%(math.pi*2) -- fun fact i started from the bottom and got to the top to add the comments so its explained later
					UpdateWheelTransform(Wheel, AnimationOffset, LRotation[Wheel.Name], SmoothSteer, Config)
					LOffset[Wheel.Name] = AnimationOffset -- Set the animation offset to give the illision the wheels are off the ground
				end
				Part:FindFirstChildOfClass("VectorForce").Force = Vector3.zero -- god i forgot that before the cars were flying
				continue
			end

			local GVel = result.Instance.AssemblyLinearVelocity -- Velocity of the ground
			local ForceCFrame = Chassis.CFrame-Chassis.Position -- just in case i use the position of that CFrame later
			if Wheel.Name:sub(1,1) == "F" then
				ForceCFrame *= CFrame.fromEulerAngles(0,math.rad(-Config.SteerAngle*SmoothSteer),0) -- steering 
			end

			local LocalVelocity = ForceCFrame:ToObjectSpace(CFrame.new(Part:GetVelocityAtPosition(result.Position)-GVel)) -- recalculating it with the ForceCFrame
			LRotation[Wheel.Name]+=math.rad(LocalVelocity.Z)%(math.pi*2) -- Rotating the wheel

			if RunService:IsClient() then
				UpdateWheelTransform(Wheel, AnimationOffset, LRotation[Wheel.Name], SmoothSteer, Config)
			end

			LOffset[Wheel.Name] = AnimationOffset -- Set the offset for the next .Stepped

			local SpringUpVector = Part.CFrame.UpVector -- a shortcut for the next parts
			local Offset = Config.SuspensionRestLength-result.Distance
			local Damping = LocalVelocity.Position.Y
			local h = math.clamp(1 - math.min(1,LocalVelocity.Z/Config.MaxSpeed*LDirection*-1),-1,1) -- power reduction at speed
			LDirection = Seat.ThrottleFloat~=0 and Seat.ThrottleFloat or LDirection -- Makes sure the car dont go in the wrong direction after releasing throttle
			local Throttle = SmoothThrottle*Config.EngineMaxTorque*math.sign(Seat.ThrottleFloat+.001*LDirection) -- should never be 0

			local ZForce, XForce, Drifting = CalculateTireForces(LocalVelocity, Throttle, h, SmoothThrottle, Config)

			local SlipAngle = math.atan2(LocalVelocity.X, math.abs(LocalVelocity.Z)) -- Used for animations
			Car.AnimationData.SlipAngle.Value += SlipAngle

			Part.Attachment:FindFirstChildOfClass("Trail").Enabled = Drifting<1 -- Honestly does this need to be explained?

			if not ((RunService:IsClient() and Seat.Occupant == Player.Character:FindFirstChildOfClass("Humanoid")) or (RunService:IsServer() and Seat.Occupant == nil)) then continue end -- if this line is removed then the car would accumulate velocity on the unused size and fling itself

			Part:FindFirstChildOfClass("Attachment").CFrame = CFrame.new(Vector3.yAxis*(-result.Distance-Part.Size.Y/2))

			local SuspensionForce = CalculateSuspensionForce(Offset, Damping, SpringUpVector, Config)

			Part:FindFirstChildOfClass("VectorForce").Force = (
				SuspensionForce -- Spring and Damper
					+ForceCFrame.LookVector*ZForce -- ZForce
					+ForceCFrame.RightVector*XForce -- XForce
					+GVel*Part.AssemblyMass /WN -- applying velocity from the ground
			) 

			if RunService:IsClient() then
				-- it look like a dumb idea but its needed for the Gizmos to show
				-- it would get removed outside of testing

				task.spawn(function()
					RunService.RenderStepped:Wait()
					Gizmo.SetStyle(Color3.new(0,0,1),0,true)
					Gizmo.Arrow:Draw(Part:FindFirstChildOfClass("Attachment").WorldCFrame.Position,Part:FindFirstChildOfClass("Attachment").WorldCFrame.Position+SpringUpVector*Offset*Config.SuspensionStiffness/Part.AssemblyMass,1,1,10)
					Gizmo.SetStyle(Color3.new(0,1,0),0,true)
					Gizmo.Arrow:Draw(Part:FindFirstChildOfClass("Attachment").WorldCFrame.Position,Part:FindFirstChildOfClass("Attachment").WorldCFrame.Position+SpringUpVector*Damping/Part.AssemblyMass,1,1,10)
					Gizmo.SetStyle((Drifting<1 and Color3.new(0.313725, 0, 0) or Color3.new(1,0,0)),0,true)
					Gizmo.Arrow:Draw(Part:FindFirstChildOfClass("Attachment").WorldCFrame.Position,Part:FindFirstChildOfClass("Attachment").WorldCFrame.Position+(ForceCFrame.RightVector*XForce+ForceCFrame.LookVector*ZForce)/Part.AssemblyMass,1,1,10)
				end)
			end
		end
	end

	table.insert(module.Cars,data)

	data.Car.Destroying:Connect(function()
		table.remove(module.Cars,table.find(module.Cars,data))
	end)

	return data
end

function module.Init() -- a convenient function to handle all the cars on client and server
	if module.initiated then return end -- as said before duplicate would be a terrible problem
	module.initiated = true

	for i,Car in workspace.Cars:GetChildren() do -- just get every cars
		module.HandleCar(Car) -- handle them
	end

	workspace.Cars.ChildAdded:Connect(module.HandleCar) -- and handle future cars

	RunService.Stepped:Connect(function(t,delta) -- run every car to avoid nesting
		for i,v in module.Cars do
			v.run(delta)
		end
	end)
end

return module
