;
; vkload.asm - Vulkan's DLL, loaded when it is first needed
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  With the DLL in b2r.exe's list of imports Windows itself would refuse to start it on a PC without
;  Vulkan, before a line of ours runs, with a message that names a file.  So it isn't there: b2r.exe
;  starts everywhere, and whoever draws asks vk_there first, and can say what is missing in words of
;  its own (ui/main.asm).
;
;  vk_there looks up Vulkan's functions, all that the list below names.  The code calls them as if
;  they were linked: each is a jump of ours to where Vulkan has it.  One that this Vulkan hasn't is
;  found out when it is called.  (The test programs, gfxview among them, are linked with Vulkan's
;  DLL.)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "cold.inc"                               ; (sys/: shorter instructions)
default rel
bits 64

global vk_there

extern LoadLibraryExA, GetProcAddress, MessageBoxW, ExitProcess

FROM          equ 0x200 | 0x800                   ; LOAD_LIBRARY_SEARCH_APPLICATION_DIR, .._SYSTEM32
NAME_MOST     equ 48                              ; the longest name, its 0 and a few

; VKS name, ... - these functions of Vulkan's, their names without vk
%macro VKS 1-*.nolist
  %rep %0
    [section .rdata]
      db %str(%1), 0
    [section .bss]
      at_%1: resq 1
    [section .text]
      global vk%1
      vk%1: jmp [at_%1]
    %rotate 1
  %endrep
%endmacro

section .rdata
s_vulkan:     db "vulkan-1.dll", 0
align 2, db 0
w_title:      dw __?utf16le?__("Back2Reality"), 0
w_old:        dw __?utf16le?__("The graphics driver's Vulkan is too old for B2R, or damaged. The newest driver from the maker of the graphics card has a good one."), 0

names:                                            ; (one behind the other, an empty one last)
section .bss align=8
slots:                                            ; where each function is, in the same order

section .text
  VKS AcquireNextImageKHR, AllocateCommandBuffers, AllocateDescriptorSets, AllocateMemory
  VKS BeginCommandBuffer, BindBufferMemory, BindImageMemory, CmdBeginRenderPass
  VKS CmdBeginRendering, CmdBindDescriptorSets, CmdBindPipeline, CmdBindVertexBuffers
  VKS CmdBlitImage, CmdClearColorImage, CmdCopyBuffer, CmdCopyBufferToImage
  VKS CmdCopyImageToBuffer, CmdDispatch, CmdDispatchIndirect, CmdDraw, CmdEndRenderPass
  VKS CmdEndRendering, CmdFillBuffer, CmdPipelineBarrier, CmdPushConstants, CmdResetQueryPool
  VKS CmdSetCullMode, CmdSetLineWidth, CmdSetScissor, CmdSetViewport, CmdWriteTimestamp
  VKS CreateBuffer, CreateCommandPool, CreateComputePipelines, CreateDescriptorPool
  VKS CreateDescriptorSetLayout, CreateDevice, CreateFence, CreateFramebuffer
  VKS CreateGraphicsPipelines, CreateImage, CreateImageView, CreateInstance
  VKS CreatePipelineLayout, CreateQueryPool, CreateRenderPass, CreateSampler, CreateSemaphore
  VKS CreateShaderModule, CreateSwapchainKHR, CreateWin32SurfaceKHR, DestroyBuffer
  VKS DestroyFramebuffer, DestroyImage, DestroyImageView, DestroyPipeline, DestroySemaphore
  VKS DestroyShaderModule, DestroySurfaceKHR, DestroySwapchainKHR, DeviceWaitIdle
  VKS EndCommandBuffer, EnumerateDeviceExtensionProperties, EnumeratePhysicalDevices
  VKS FreeDescriptorSets, FreeMemory, GetBufferMemoryRequirements, GetDeviceProcAddr
  VKS GetDeviceQueue, GetImageMemoryRequirements, GetPhysicalDeviceFeatures
  VKS GetPhysicalDeviceFeatures2, GetPhysicalDeviceMemoryProperties
  VKS GetPhysicalDeviceProperties, GetPhysicalDeviceProperties2
  VKS GetPhysicalDeviceQueueFamilyProperties, GetPhysicalDeviceSurfaceCapabilitiesKHR
  VKS GetPhysicalDeviceSurfacePresentModesKHR, GetPhysicalDeviceSurfaceSupportKHR
  VKS GetPhysicalDeviceWin32PresentationSupportKHR, GetQueryPoolResults, GetSwapchainImagesKHR
  VKS MapMemory, QueuePresentKHR, QueueSubmit, QueueWaitIdle, ResetCommandBuffer, ResetFences
  VKS UpdateDescriptorSets, WaitForFences

section .rdata
  db 0
section .text

; vk_there() -> eax = 1: this PC has Vulkan's DLL, and its functions can be called
vk_there:
  push rbx
  push rsi
  push rdi
  sub rsp, 32 + NAME_MOST
  lea rcx, [s_vulkan]
  xor edx, edx
  mov r8d, FROM
  call LoadLibraryExA
  test rax, rax
  jz .out
  mov rbx, rax
  lea rsi, [names]
  lea rdi, [slots]
.next:
  lea rdx, [rsp + 32]                             ; the whole name
  mov word [rdx], "vk"
  xor ecx, ecx
.letter:
  lodsb
  mov [rdx + rcx + 2], al
  inc ecx
  test al, al
  jnz .letter
  mov rcx, rbx
  call GetProcAddress
  test rax, rax
  jnz .put
  lea rax, [vk_old]
.put:
  stosq
  cmp byte [rsi], 0
  jne .next
  mov eax, 1
.out:
  BACK 32 + NAME_MOST, rbx, rsi, rdi

; in the place of a function that isn't there.  Without it there is no going on
vk_old:
  sub rsp, 40
  xor ecx, ecx
  lea rdx, [w_old]
  lea r8, [w_title]
  mov r9d, 0x10                                   ; MB_ICONERROR
  call MessageBoxW
  mov ecx, 3
  call ExitProcess
