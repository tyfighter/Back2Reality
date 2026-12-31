;
; vulkan.asm - the interface's way to the graphics card
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  draw.asm makes a list of boxes, and this shows it: one pipeline with two small shaders (ui.vert,
;  ui.frag), one draw call for the whole list, and one more for each image in it.  The interface
;  draws with Vulkan as its machines do, with an instance and a device of its own, for they are
;  processes of their own.  Each of its windows has a swapchain.
;
;  B2R is nothing without Vulkan, so there is no other way to draw.  Where there is none, or too old
;  a one, dr_start says what is missing, and main.asm shows that in a message box.
;
;  One thread, the interface's: so what Vulkan is to be told lies here in tables, and the handles
;  are filled in as they are made.  One list is on its way to the card at a time.  The next paint
;  waits for it, which takes no time: the card was done with it long before.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%define DRAW_HERE 1
%include "ui.inc"
%include "osutil.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

global dr_start, dr_why, dr_begin, dr_end, dr_close, dr_shot, dr_image, dr_drop, dr_look, at_copy, quads, dr_dev

extern quads_n, batches, batch_n, dr_full, clip_now, v_scale, v_fade               ; (draw.asm)
extern tx_reset                                                                    ; (text.asm)
extern fr_all_dirty                                                                ; (frame.asm)
extern vk_there                                                                    ; (gfx/vkload.asm)
extern os_valloc, os_vfree, os_write_file                                          ; (sys/osutil.asm)
extern GetModuleHandleW, wsprintfW, GetTickCount64
extern vkCreateInstance, vkEnumeratePhysicalDevices, vkGetPhysicalDeviceProperties, vkGetPhysicalDeviceMemoryProperties
extern vkGetPhysicalDeviceQueueFamilyProperties, vkGetPhysicalDeviceWin32PresentationSupportKHR, vkCreateDevice
extern vkGetDeviceQueue, vkCreateCommandPool, vkAllocateCommandBuffers, vkCreateFence, vkCreateSemaphore, vkCreateSampler
extern vkCreateDescriptorSetLayout, vkCreateDescriptorPool, vkAllocateDescriptorSets, vkFreeDescriptorSets
extern vkUpdateDescriptorSets, vkCreatePipelineLayout, vkCreateShaderModule, vkDestroyShaderModule, vkCreateGraphicsPipelines
extern vkCreateBuffer, vkGetBufferMemoryRequirements, vkBindBufferMemory, vkAllocateMemory, vkMapMemory, vkFreeMemory
extern vkDestroyBuffer, vkCreateImage, vkGetImageMemoryRequirements, vkBindImageMemory, vkCreateImageView, vkDestroyImage
extern vkDestroyImageView, vkCreateWin32SurfaceKHR, vkGetPhysicalDeviceSurfaceSupportKHR
extern vkGetPhysicalDeviceSurfaceCapabilitiesKHR, vkCreateSwapchainKHR, vkGetSwapchainImagesKHR, vkDestroySwapchainKHR
extern vkDestroySemaphore, vkDestroySurfaceKHR, vkAcquireNextImageKHR, vkQueuePresentKHR, vkQueueSubmit, vkQueueWaitIdle
extern vkWaitForFences, vkResetFences, vkBeginCommandBuffer, vkEndCommandBuffer, vkCmdPipelineBarrier
extern vkCmdCopyBufferToImage, vkCmdCopyImageToBuffer, vkCmdBlitImage, vkCmdBeginRendering, vkCmdEndRendering
extern vkCmdBindPipeline, vkCmdSetViewport, vkCmdSetScissor, vkCmdPushConstants, vkCmdBindVertexBuffers
extern vkCmdBindDescriptorSets, vkCmdDraw

IMAGES       equ 80                               ; the most images at a time (dr_image),
UPLOADS      equ 512                              ;   the most shapes on their way to the atlas,
STAGING      equ 1 << 20                          ;   and the room for them
CARDS        equ 16
FAMILIES     equ 16
AGAIN_MS     equ 1000                             ; so long after one device was begun, at least, comes the next

; Vulkan's numbers
API_1_3      equ 1 << 22 | 3 << 12
FMT_R8          equ 9                              ; VkFormat: .._UNORM,
FMT_RGBA8       equ 37
FMT_BGRA8       equ 44
FMT_RGBA8_UINT  equ 41
FMT_RG16_SINT   equ 82
FMT_RGBA16_SINT equ 96
COPY_FROM    equ 1                                ; what an image or a buffer is used for: TRANSFER_SRC,
COPY_TO      equ 2                                ;   TRANSFER_DST,
SAMPLED      equ 4                                ;   an image: SAMPLED,
TARGET       equ 0x10                             ;   COLOR_ATTACHMENT; a buffer:
VERTICES     equ 0x80                             ;   VERTEX_BUFFER
THE_CARDS    equ 1                                ; memory: DEVICE_LOCAL,
OURS         equ 2 | 4                            ;   HOST_VISIBLE and HOST_COHERENT,
CACHED       equ 8                                ;   HOST_CACHED
SUBOPTIMAL   equ 1000001003                       ; VkResult: VK_SUBOPTIMAL_KHR,
OUT_OF_DATE  equ -1000001004                      ;   VK_ERROR_OUT_OF_DATE_KHR,
NO_SURFACE   equ -1000000000                      ;   VK_ERROR_SURFACE_LOST_KHR

struc buf_t                                       ; a buffer in memory that the card and we reach
  .buf:  resq 1
  .mem:  resq 1
  .ptr:  resq 1
endstruc
struc image_t
  .img:  resq 1
  .mem:  resq 1
  .view: resq 1
  .set:  resq 1                                   ; the shader's: its descriptor set
  .dev:  resq 1                                   ; its device; 0: this one is free
  .w:    resd 1
  .h:    resd 1
endstruc

section .rdata
align 8, db 0
inst_exts:   ADDRS s_surface, s_win32
dev_exts:    ADDRS s_swapchain
; what an image is for, a time: its layout, the access, the stage (become)
struc state_t
  .layout: resd 1
  .access: resd 1
  .stage:  resd 1
  .pad:    resd 1
endstruc
AS_NEW       equ 0
AS_COPY_TO   equ 1
AS_COPY_FROM equ 2
AS_READ      equ 3                                ; by the fragment shader
AS_TARGET    equ 4
AS_SHOWN     equ 5
AS_GOT       equ 6                                ; a window's, of which nothing is wanted any more
states:      dd 0, 0, 1, 0                        ; UNDEFINED, TOP_OF_PIPE
             dd 7, 0x1000, 0x1000, 0              ; TRANSFER_DST_OPTIMAL, TRANSFER_WRITE, TRANSFER
             dd 6, 0x800, 0x1000, 0               ; TRANSFER_SRC_OPTIMAL, TRANSFER_READ
             dd 5, 0x20, 0x80, 0                  ; SHADER_READ_ONLY_OPTIMAL, SHADER_READ, FRAGMENT_SHADER
             dd 2, 0x180, 0x400, 0                ; COLOR_ATTACHMENT_OPTIMAL, .._READ and _WRITE, .._OUTPUT
             dd 1000001002, 0, 0x2000, 0          ; PRESENT_SRC_KHR, BOTTOM_OF_PIPE
             dd 0, 0, 0x400, 0                    ; (after the semaphore, which that stage waits for)
priority:    dd 1.0
stage_out:   dd 0x400                             ; COLOR_ATTACHMENT_OUTPUT
fmt_bgra:    dd FMT_BGRA8
twos:        dd 2.0, 2.0
textlook:    dd 0.5556, 1.0                       ; ui.frag's View: the text's gamma of 1.8, its contrast
align 4, db 0
spv_vert:    incbin "ui_vert.spv"
VERT_BYTES   equ $ - spv_vert
spv_frag:    incbin "ui_frag.spv"
FRAG_BYTES   equ $ - spv_frag
s_name:      db "Back2Reality", 0
s_main:      db "main", 0
s_surface:   db "VK_KHR_surface", 0
s_win32:     db "VK_KHR_win32_surface", 0
s_swapchain: db "VK_KHR_swapchain", 0
WSTR w_none, "B2R draws with Vulkan, and this PC has none. It is part of the graphics driver: the newest one from the maker of the graphics card has it."
WSTR w_old, "B2R needs Vulkan 1.3. The graphics card, %S, has %u.%u with the driver it has now. A newer driver may have it."
WSTR w_fails, "Vulkan doesn't start on the graphics card, %S (error %d). A newer driver may help."

; ── what Vulkan is told ───────────────────────────────────────────────────────────────────────
;  These structures of Vulkan's are zeros for the most part.  They stand in .bss, and in the program
;  is a list of what isn't 0 in them (made), which dr_make stores there: a byte an item, how far it
;  lies behind the one before (a multiple of 4) and what follows, ITEM_...
ITEM_BYTE    equ 0                                ; a number in a byte, for 4 bytes there
ITEM_DWORD   equ 1                                ; one in 4
ITEM_ADDRESS equ 2                                ; an address (its distance from the program's start)
ITEM_END     equ 3
%assign made_gap 0

; N number, ...: 4 bytes each.  A address, ...: 8 bytes each, 0 or the name of what is there
%macro N 1-*.nolist
  %rep %0
    resd 1
    %ifidn %1, 0
      %assign made_gap made_gap + 4
    %else
      [section .rdata]
      times ((%1) >= 0 && (%1) < 256) db made_gap | ITEM_BYTE, %1
      times ((%1) < 0 || (%1) >= 256) db made_gap | ITEM_DWORD
      times ((%1) < 0 || (%1) >= 256) dd %1
      __?SECT?__
      %assign made_gap 0
    %endif
    %rotate 1
  %endrep
%endmacro
%macro A 1-*.nolist
  %rep %0
    resq 1
    %ifidn %1, 0
      %assign made_gap made_gap + 8
    %else
      [section .rdata]
      db made_gap | ITEM_ADDRESS
      dd %1 wrt ..imagebase
      __?SECT?__
      %assign made_gap 0
    %endif
    %rotate 1
  %endrep
%endmacro
%macro VKS 1.nolist                               ; how each of Vulkan's structures begins: its
                                                  ; number, no pNext
  N %1, 0
  A 0
%endmacro

section .rdata
made:
section .bss align=16
app:         VKS 0                                ; VkApplicationInfo
             A s_name, 0, s_name
             N 0, API_1_3
inst_ci:     VKS 1                                ; VkInstanceCreateInfo
             N 0, 0
             A app
             N 0, 0
             A 0
             N 2, 0
             A inst_exts
queue_ci:    VKS 2                                ; VkDeviceQueueCreateInfo
             N 0
.family:     N 0
             N 1, 0
             A priority
wanted:      VKS 1000044003                       ; VkPhysicalDeviceDynamicRenderingFeatures
             N 1, 0
dev_ci:      N 3, 0                               ; VkDeviceCreateInfo
             A wanted
             N 0, 1
             A queue_ci
             N 0, 0
             A 0
             N 1, 0
             A dev_exts
             A 0
pool_ci:     VKS 39                               ; VkCommandPoolCreateInfo
             N 2                                  ; RESET_COMMAND_BUFFER
.family:     N 0
cmd_ai:      VKS 40                               ; VkCommandBufferAllocateInfo
.pool:       A 0
             N 0, 1
fence_ci:    VKS 8                                ; VkFenceCreateInfo
             N 0, 0
sem_ci:      VKS 9                                ; VkSemaphoreCreateInfo
             N 0, 0
sampler_ci:  VKS 31                               ; VkSamplerCreateInfo: linear in all ways,
             N 0, 1, 1, 1
             N 2, 2, 2                            ;   CLAMP_TO_EDGE
             N 0, 0, 0, 0, 0
             N 0, __?float32?__(1000.0)           ;   (all of its sizes)
             N 0, 0
set_bind:    N 0, 1, 1, 0x10                      ; VkDescriptorSetLayoutBinding: one image with its
             A 0                                  ;   sampler, for the fragment shader
set_ci:      VKS 32                               ; VkDescriptorSetLayoutCreateInfo
             N 0, 1
             A set_bind
sets_n:      N 1, IMAGES + 1                      ; VkDescriptorPoolSize
sets_ci:     VKS 33                               ; VkDescriptorPoolCreateInfo
             N 1, IMAGES + 1                      ; FREE_DESCRIPTOR_SET
             N 1, 0
             A sets_n
set_ai:      VKS 34                               ; VkDescriptorSetAllocateInfo
.pool:       A 0
             N 1, 0
             A set_lays
set_lays:    A 0, 0                               ; (one kind: the atlas' set, and the image's)
set_image:                                        ; VkDescriptorImageInfo
.sampler:    A 0
.view:       A 0
             N 5, 0                               ; SHADER_READ_ONLY_OPTIMAL
set_write:   VKS 35                               ; VkWriteDescriptorSet
.set:        A 0
             N 0, 0, 1, 1
             A set_image, 0, 0
pushed:      N 0x11, 0, 16                        ; VkPushConstantRange: both shaders'
             N 0
lay_ci:      VKS 30                               ; VkPipelineLayoutCreateInfo
             N 0, 2
             A set_lays
             N 1, 0
             A pushed
vert_ci:     VKS 16                               ; VkShaderModuleCreateInfo
             A 0
             N VERT_BYTES, 0
             A spv_vert
frag_ci:     VKS 16
             A 0
             N FRAG_BYTES, 0
             A spv_frag
stages:      VKS 18                               ; VkPipelineShaderStageCreateInfo: the vertex
             N 0, 1
.vert:       A 0
             A s_main, 0
             VKS 18                               ;   and the fragment shader
             N 0, 0x10
.frag:       A 0
             A s_main, 0
quad_bind:   N 0, quad_t_size, 1                  ; VkVertexInputBindingDescription: a quad_t an instance
quad_attr:   N 0, 0, FMT_RGBA16_SINT, quad_t.box      ; VkVertexInputAttributeDescription: ui.vert's inputs
             N 1, 0, FMT_RGBA16_SINT, quad_t.clip
             N 2, 0, FMT_RGBA8, quad_t.colour
             N 3, 0, FMT_RGBA8_UINT, quad_t.kind
             N 4, 0, FMT_RG16_SINT, quad_t.at
             N 0                                  ; (a whole number of quadwords)
quad_ci:     VKS 19                               ; VkPipelineVertexInputStateCreateInfo
             N 0, 1
             A quad_bind
             N 5, 0
             A quad_attr
strip_ci:    VKS 20                               ; VkPipelineInputAssemblyStateCreateInfo
             N 0, 4, 0, 0                         ; TRIANGLE_STRIP
port_ci:     VKS 22                               ; VkPipelineViewportStateCreateInfo
             N 0, 1
             A 0
             N 1, 0
             A 0
raster_ci:   VKS 23                               ; VkPipelineRasterizationStateCreateInfo
             N 0, 0, 0, 0, 0, 0, 0
             N 0, 0, 0, __?float32?__(1.0), 0
sample_ci:   VKS 24                               ; VkPipelineMultisampleStateCreateInfo
             N 0, 1, 0, 0
             A 0
             N 0, 0
blend:       N 1                                  ; VkPipelineColorBlendAttachmentState: what is drawn
             N 1, 7, 0                            ;   + (1 - its alpha) * what was there
             N 1, 7, 0
             N 15
blend_ci:    VKS 26                               ; VkPipelineColorBlendStateCreateInfo
             N 0, 0, 0, 1
             A blend
             N 0, 0, 0, 0
later:       N 0, 1                               ; VIEWPORT, SCISSOR
later_ci:    VKS 27                               ; VkPipelineDynamicStateCreateInfo
             N 0, 2
             A later
target_ci:   VKS 1000044002                       ; VkPipelineRenderingCreateInfo
             N 0, 1
             A fmt_bgra
             N 0, 0
pipe_ci:     N 28, 0                              ; VkGraphicsPipelineCreateInfo
             A target_ci
             N 0, 2
             A stages, quad_ci, strip_ci, 0, port_ci, raster_ci, sample_ci, 0, blend_ci, later_ci
.layout:     A 0
             A 0, 0, 0
             N -1, 0
buffer_ci:   VKS 12                               ; VkBufferCreateInfo
             A 0
.bytes:      A 0
.usage:      N 0
             N 0, 0, 0
             A 0
mem_ai:      VKS 5                                ; VkMemoryAllocateInfo
.bytes:      A 0
.type:       N 0, 0
image_ci:    VKS 14                               ; VkImageCreateInfo
             N 0, 1                               ; of two dimensions
.format:     N 0
.size:       N 0, 0, 1
.levels:     N 1
             N 1, 1, 0                            ; one layer, one sample, OPTIMAL
.usage:      N 0
             N 0, 0, 0
             A 0
             N 0, 0
view_ci:     VKS 15                               ; VkImageViewCreateInfo
             A 0
.image:      A 0
             N 1                                  ; of two dimensions
.format:     N 0
             N 0, 0, 0, 0
             N 1, 0
.levels:     N 1
             N 0, 1, 0
surface_ci:  VKS 1000009000                       ; VkWin32SurfaceCreateInfoKHR
             A 0
.program:    A 0
.window:     A 0
chain_ci:    VKS 1000001000                       ; VkSwapchainCreateInfoKHR
             A 0
.surface:    A 0
.images:     N 0
             N FMT_BGRA8, 0                           ; SRGB_NONLINEAR
.size:       N 0, 0
             N 1, TARGET, 0, 0, 0
             A 0
.turned:     N 0
             N 1, 2, 1                            ; opaque; FIFO: at the next refresh; clipped
.old:        A 0
begin_ci:    VKS 42                               ; VkCommandBufferBeginInfo
             N 1, 0                               ; ONE_TIME_SUBMIT
             A 0
barrier:     VKS 45                               ; VkImageMemoryBarrier
.src:        N 0
.dst:        N 0
.old:        N 0
.new:        N 0
             N -1, -1
.image:      A 0
             N 1
.level:      N 0
.levels:     N 1
             N 0, 1, 0
attach:      VKS 1000044001                       ; VkRenderingAttachmentInfo
.view:       A 0
             N 2, 0
             A 0
             N 0, 1, 0                            ; cleared first, and kept
             N 0, 0, 0, 0, 0
render:      VKS 1000044000                       ; VkRenderingInfo
             N 0
.area:       N 0, 0
.size:       N 0, 0
             N 1, 0, 1
             A attach, 0, 0
submit:      VKS 4                                ; VkSubmitInfo
.waits:      N 0, 0
             A vk_ready, stage_out
             N 1, 0
             A vk_cmd
.signals:    N 0, 0
.signal:     A 0
present:     VKS 1000001001                       ; VkPresentInfoKHR
             N 1, 0
.wait:       A 0
             N 1, 0
.chain:      A 0
             A image_now, 0
to_us:       VKS 46                               ; VkMemoryBarrier: what the card wrote, for us to read
             N 0x1000, 0x2000
region:      A 0                                  ; VkBufferImageCopy: a whole image
             N 0, 0
             N 1, 0, 0, 1
             N 0, 0, 0
.size:       N 0, 0, 1
blit:        N 1                                  ; VkImageBlit: a size of an image into the next smaller
.from:       N 0
             N 0, 1
             N 0, 0, 0
.from_size:  N 0, 0, 1
             N 1
.to:         N 0
             N 0, 1
             N 0, 0, 0
.to_size:    N 0, 0, 1
%unmacro N 1-*
%unmacro A 1-*

section .rdata
             db ITEM_END
section .bss
alignb 16
vk_inst:     resq 1
vk_card:     resq 1                               ; its VkPhysicalDevice
dr_dev:      resq 1                               ; 0: not started
vk_queue:    resq 1
vk_cmd:      resq 1
vk_fence:    resq 1                               ; signalled once the card has done what it got
vk_ready:    resq 1                               ; a semaphore: a window's next image is there
vk_pipe:     resq 1
feed:        resb buf_t_size                      ; the list, and behind it the shapes for the atlas
quads:       resq 1                               ; the list: QUADS quad_t, in that buffer
atlas:       resb image_t_size
images:      resb image_t_size * IMAGES
dr_why:      resq 1                               ; what dr_start missed, UTF-16
begun:       resq 1                               ; when dr_begin last began a new device (GetTickCount64)
busy:        resd 1                               ; 1: the card has something of ours to do
lost:        resd 1                               ; 1: the device is
image_now:   resd 1                               ; which of a window's images is drawn into
count:       resd 1                               ; (vkEnumerate..: how many)
up_n:        resd 1                               ; shapes on their way to the atlas: how many,
up_at:       resd 1                               ;   and the bytes they take
up_list_ptr: array 56 * UPLOADS                   ; each one's VkBufferImageCopy
cards:       resq CARDS
props:       resb 824                             ; VkPhysicalDeviceProperties
memory:      resb 520                             ; VkPhysicalDeviceMemoryProperties
families:    resb 24 * FAMILIES                   ; VkQueueFamilyProperties
needs:       resq 3                               ; VkMemoryRequirements
caps:        resb 56                              ; VkSurfaceCapabilitiesKHR
view_now:    resd 4                               ; ui.vert's View
port:        resd 6                               ; VkViewport
sets_now:    resq 2
why:         resw 512

section .text

; ── the device ────────────────────────────────────────────────────────────────────────────────
%macro MAKE 3                                     ; an object of the device: which call, of which structure, where to
  mov rcx, [dr_dev]
  lea rdx, [%2]
  xor r8d, r8d
  lea r9, [%3]
  call %1
  test eax, eax
  jnz .fails
%endmacro

; dr_make(): Vulkan's structures as they are at the start, out of the list `made`.  Clobbers rax,
; rcx, rdx, rsi, rdi
dr_make:
  lea rsi, [made]
  lea rdi, [app]
  lea rdx, [__ImageBase]
.next:
  xor eax, eax
  lodsb
  mov ecx, eax
  and ecx, ~3
  add rdi, rcx
  and eax, 3
  jz .byte
  dec eax
  jz .dword
  dec eax
  jnz .out
  lodsd
  add rax, rdx
  stosq
  jmp .next
.byte:
  lodsb
  stosd
  jmp .next
.dword:
  lodsd
  stosd
  jmp .next
.out:
  ret

; dr_start() -> eax = 1; 0: this PC has no Vulkan that will do, and dr_why says what is missing
FN dr_start, 32 + 48, rbx, rsi, rdi
  mov eax, 1
  cmp qword [dr_dev], 0
  jne .out
  lea rax, [w_none]
  mov [dr_why], rax
  cmp dword [inst_ci], 0                          ; (the first time)
  jne .made
  call dr_make
.made:
  call vk_there
  test eax, eax
  jz .no
  cmp qword [vk_inst], 0
  jne .cards
  lea rcx, [inst_ci]
  xor edx, edx
  lea r8, [vk_inst]
  call vkCreateInstance
  test eax, eax
  jnz .no                                         ; (Vulkan's DLL, and no driver for it)
.cards:                                           ; the first graphics card with memory of its own, or the
  mov dword [count], CARDS                        ; first one there is: as gfx/vk.asm chooses for a machine
  mov rcx, [vk_inst]
  lea rdx, [count]
  lea r8, [cards]
  call vkEnumeratePhysicalDevices
  test eax, eax
  js .no
  cmp dword [count], 0
  je .no
  xor ebx, ebx
.card:
  lea rcx, [cards]
  mov rcx, [rcx + rbx * 8]
  mov [vk_card], rcx
  lea rdx, [props]
  call vkGetPhysicalDeviceProperties
  cmp dword [props + 16], 2                       ; DISCRETE_GPU
  je .chosen
  inc ebx
  cmp ebx, [count]
  jb .card
  mov rcx, [cards]
  mov [vk_card], rcx
  lea rdx, [props]
  call vkGetPhysicalDeviceProperties
.chosen:
  mov r9d, [props]
  cmp r9d, API_1_3
  jb .old
  mov rcx, [vk_card]
  lea rdx, [memory]
  call vkGetPhysicalDeviceMemoryProperties
  mov dword [count], FAMILIES                     ; a family of queues that draws and shows windows
  mov rcx, [vk_card]
  lea rdx, [count]
  lea r8, [families]
  call vkGetPhysicalDeviceQueueFamilyProperties
  xor ebx, ebx
  or eax, -1
.family:
  cmp ebx, [count]
  jae .fails
  imul ecx, ebx, 24
  lea rdx, [families]
  test byte [rdx + rcx], 1                        ; GRAPHICS
  jz .other
  mov rcx, [vk_card]
  mov edx, ebx
  call vkGetPhysicalDeviceWin32PresentationSupportKHR
  test eax, eax
  mov eax, -1
  jnz .device
.other:
  inc ebx
  jmp .family
.device:
  mov [queue_ci.family], ebx
  mov [pool_ci.family], ebx
  mov rcx, [vk_card]
  lea rdx, [dev_ci]
  xor r8d, r8d
  lea r9, [dr_dev]
  call vkCreateDevice
  test eax, eax
  jnz .fails
  mov rcx, [dr_dev]
  mov edx, ebx
  xor r8d, r8d
  lea r9, [vk_queue]
  call vkGetDeviceQueue
  MAKE vkCreateCommandPool, pool_ci, cmd_ai.pool
  mov rcx, [dr_dev]
  lea rdx, [cmd_ai]
  lea r8, [vk_cmd]
  call vkAllocateCommandBuffers
  test eax, eax
  jnz .fails
  mov [busy], eax                                 ; (nothing is on its way)
  mov [up_n], eax
  mov [up_at], eax
  MAKE vkCreateFence, fence_ci, vk_fence
  MAKE vkCreateSemaphore, sem_ci, vk_ready
  MAKE vkCreateSampler, sampler_ci, set_image.sampler
  MAKE vkCreateDescriptorPool, sets_ci, set_ai.pool
  MAKE vkCreateDescriptorSetLayout, set_ci, set_lays
  mov rax, [set_lays]
  mov [set_lays + 8], rax
  MAKE vkCreatePipelineLayout, lay_ci, pipe_ci.layout
  MAKE vkCreateShaderModule, vert_ci, stages.vert
  MAKE vkCreateShaderModule, frag_ci, stages.frag
  mov rcx, [dr_dev]
  xor edx, edx
  mov r8d, 1
  lea r9, [pipe_ci]
  mov [rsp + 32], rdx
  lea rax, [vk_pipe]
  mov [rsp + 40], rax
  call vkCreateGraphicsPipelines
  test eax, eax
  jnz .fails
  mov rcx, [dr_dev]
  mov rdx, [stages.vert]
  xor r8d, r8d
  call vkDestroyShaderModule
  mov rcx, [dr_dev]
  mov rdx, [stages.frag]
  xor r8d, r8d
  call vkDestroyShaderModule
  lea rcx, [feed]
  mov edx, QUADS * quad_t_size + STAGING
  mov r8d, VERTICES | COPY_FROM
  mov r9d, OURS
  call buf_make
  test eax, eax
  jz .fails
  mov rax, [feed + buf_t.ptr]
  mov [quads], rax
  mov dword [image_ci.levels], 1
  lea rcx, [atlas]
  mov rdx, ATLAS << 32 | ATLAS
  mov r8d, FMT_R8
  mov r9d, SAMPLED | COPY_TO
  call image_make
  test eax, eax
  jz .fails
  call gpu_open
  mov rcx, [atlas + image_t.img]
  xor edx, edx                                    ; (AS_NEW)
  mov r8d, AS_READ
  mov r9d, 1 << 16
  call become
  xor ecx, ecx
  call gpu_go
  test eax, eax
  jnz .fails
  call tx_reset                                   ; (nothing is in the atlas)
  mov eax, 1
.out:
  OUT
.old:
  lea rcx, [why]
  lea rdx, [w_old]
  lea r8, [props + 20]                            ; its name
  mov eax, r9d
  shr r9d, 22
  and r9d, 127
  shr eax, 12
  and eax, 1023
  mov [rsp + 32], eax
  jmp .say
.fails:
  lea rcx, [why]
  lea rdx, [w_fails]
  lea r8, [props + 20]
  mov r9d, eax
.say:
  call wsprintfW
  lea rax, [why]
  mov [dr_why], rax
  and qword [dr_dev], 0                           ; (what was made of it stays: a program that can't
                                                  ; draw ends)
.no:
  xor eax, eax
FNEND

; dr_lost: the device is lost (its driver was changed, or the card had to be reset), and all that was made with it.
; dr_begin makes another one.  The windows' and the images' own go as they are met with again, each knows its device
dr_lost:
  mov dword [lost], 1
  ret

; dr_look: (ten times a second) while there is no device all windows want to be painted, so that they are once it is back
FN dr_look, 32
  cmp dword [lost], 0
  jne .paint
  cmp qword [dr_dev], 0
  jne .out
.paint:
  call fr_all_dirty
.out:
FNEND

; gpu_mem(rcx = where its handle goes, edx = what it has to be: THE_CARDS, OURS ...) -> eax = 1: memory for [needs]
FN gpu_mem, 32, rbx
  mov rbx, rcx
  xor eax, eax
.type:
  cmp eax, [memory]
  jae .no
  bt dword [needs + 16], eax                      ; (which types will do)
  jnc .next
  lea rcx, [memory + 4]
  mov ecx, [rcx + rax * 8]
  and ecx, edx
  cmp ecx, edx
  je .found
.next:
  inc eax
  jmp .type
.found:
  mov [mem_ai.type], eax
  mov rax, [needs]
  mov [mem_ai.bytes], rax
  mov rcx, [dr_dev]
  lea rdx, [mem_ai]
  xor r8d, r8d
  mov r9, rbx
  call vkAllocateMemory
  test eax, eax
  jnz .no
  inc eax
  OUT
.no:
  xor eax, eax
FNEND

; buf_make(rcx = buf_t, edx = bytes, r8d = what for, r9d = OURS, and CACHED if we read it) -> eax = 1
FN buf_make, 32 + 32, rbx, rsi
  mov rbx, rcx
  mov esi, r9d
  mov edx, edx
  mov [buffer_ci.bytes], rdx
  mov [buffer_ci.usage], r8d
  mov rcx, [dr_dev]
  lea rdx, [buffer_ci]
  xor r8d, r8d
  lea r9, [rbx + buf_t.buf]
  call vkCreateBuffer
  test eax, eax
  jnz .no
  mov rcx, [dr_dev]
  mov rdx, [rbx + buf_t.buf]
  lea r8, [needs]
  call vkGetBufferMemoryRequirements
  lea rcx, [rbx + buf_t.mem]
  mov edx, esi
  call gpu_mem
  test eax, eax
  jnz .bind
  lea rcx, [rbx + buf_t.mem]                      ; (none that is cached: slower to read)
  mov edx, OURS
  call gpu_mem
  test eax, eax
  jz .no
.bind:
  mov rcx, [dr_dev]
  mov rdx, [rbx + buf_t.buf]
  mov r8, [rbx + buf_t.mem]
  xor r9d, r9d
  call vkBindBufferMemory
  test eax, eax
  jnz .no
  mov rcx, [dr_dev]
  mov rdx, [rbx + buf_t.mem]
  xor r8d, r8d
  mov r9, -1
  mov qword [rsp + 32], 0
  lea rax, [rbx + buf_t.ptr]
  mov [rsp + 40], rax
  call vkMapMemory
  test eax, eax
  jnz .no
  inc eax
  OUT
.no:
  xor eax, eax
FNEND

FN buf_free, 32, rbx                              ; (rcx = buf_t)
  mov rbx, rcx
  mov rcx, [dr_dev]
  mov rdx, [rbx + buf_t.buf]
  xor r8d, r8d
  call vkDestroyBuffer
  mov rcx, [dr_dev]
  mov rdx, [rbx + buf_t.mem]
  xor r8d, r8d
  call vkFreeMemory
FNEND

; image_make(rcx = image_t, rdx = its width, and its height above, r8d = its format, r9d = what for; image_ci.levels: how many
; sizes it has) -> eax = 1.  One for the shader has its descriptor set
FN image_make, 32 + 16, rbx
  mov rbx, rcx
  mov [rbx + image_t.w], rdx
  mov [image_ci.size], rdx
  mov [image_ci.format], r8d
  mov [image_ci.usage], r9d
  mov [view_ci.format], r8d
  mov eax, [image_ci.levels]
  mov [view_ci.levels], eax
  mov rcx, [dr_dev]
  mov [rbx + image_t.dev], rcx
  lea rdx, [image_ci]
  xor r8d, r8d
  lea r9, [rbx + image_t.img]
  call vkCreateImage
  test eax, eax
  jnz .no
  mov rcx, [dr_dev]
  mov rdx, [rbx + image_t.img]
  lea r8, [needs]
  call vkGetImageMemoryRequirements
  lea rcx, [rbx + image_t.mem]
  mov edx, THE_CARDS
  call gpu_mem
  test eax, eax
  jz .no
  mov rcx, [dr_dev]
  mov rdx, [rbx + image_t.img]
  mov r8, [rbx + image_t.mem]
  xor r9d, r9d
  call vkBindImageMemory
  test eax, eax
  jnz .no
  mov rcx, [rbx + image_t.img]
  lea rdx, [rbx + image_t.view]
  call view_make
  test eax, eax
  jz .no
  test dword [image_ci.usage], SAMPLED
  jz .done
  mov rcx, [dr_dev]
  lea rdx, [set_ai]
  lea r8, [rbx + image_t.set]
  call vkAllocateDescriptorSets
  test eax, eax
  jnz .no
  mov rax, [rbx + image_t.view]
  mov [set_image.view], rax
  mov rax, [rbx + image_t.set]
  mov [set_write.set], rax
  mov rcx, [dr_dev]
  mov edx, 1
  lea r8, [set_write]
  xor r9d, r9d
  mov [rsp + 32], r9
  call vkUpdateDescriptorSets
.done:
  mov eax, 1
  OUT
.no:
  mov rcx, rbx
  call image_free
  xor eax, eax
FNEND

; view_make(rcx = a VkImage, rdx = where its view goes; view_ci.format, .levels) -> eax = 1
FN view_make, 32
  mov [view_ci.image], rcx
  mov r9, rdx
  mov rcx, [dr_dev]
  lea rdx, [view_ci]
  xor r8d, r8d
  call vkCreateImageView
  test eax, eax
  setz al
  movzx eax, al
FNEND

; image_free(rcx = image_t): it goes, with whatever there is of it; the card is done with it
FN image_free, 32 + 16, rbx
  mov rbx, rcx
  mov rax, [rbx + image_t.dev]
  test rax, rax
  jz .out
  cmp qword [rbx + image_t.set], 0
  je .view
  cmp rax, [dr_dev]                               ; (a lost device's pool is lost too)
  jne .view
  mov rcx, rax
  mov rdx, [set_ai.pool]
  mov r8d, 1
  lea r9, [rbx + image_t.set]
  call vkFreeDescriptorSets
.view:                                            ; (0 is fine for these three)
  mov rcx, [rbx + image_t.dev]
  mov rdx, [rbx + image_t.view]
  xor r8d, r8d
  call vkDestroyImageView
  mov rcx, [rbx + image_t.dev]
  mov rdx, [rbx + image_t.img]
  xor r8d, r8d
  call vkDestroyImage
  mov rcx, [rbx + image_t.dev]
  mov rdx, [rbx + image_t.mem]
  xor r8d, r8d
  call vkFreeMemory
  xor eax, eax
  mov [rbx + image_t.img], rax
  mov [rbx + image_t.mem], rax
  mov [rbx + image_t.view], rax
  mov [rbx + image_t.set], rax
  mov [rbx + image_t.dev], rax
.out:
FNEND

; ── what the card is told to do ───────────────────────────────────────────────────────────────
; gpu_open: from here on vk_cmd takes commands
FN gpu_open, 32
  call gpu_done
  mov rcx, [vk_cmd]
  lea rdx, [begin_ci]
  call vkBeginCommandBuffer                       ; (what it had is forgotten)
FNEND

; gpu_go(ecx = 1: a window's: once its image is there, and submit.signal says when it is drawn) -> eax = 0: the card does it;
; else Vulkan's error
FN gpu_go, 32
  mov [submit.waits], ecx
  mov [submit.signals], ecx
  mov rcx, [vk_cmd]
  call vkEndCommandBuffer
  mov rcx, [vk_queue]
  mov edx, 1
  lea r8, [submit]
  mov r9, [vk_fence]
  call vkQueueSubmit
  test eax, eax
  jnz .lost
  mov dword [busy], 1
  OUT
.lost:
  mov dword [lost], 1
FNEND

; gpu_done: until the card has done what it got.  That takes longer than a moment only if the card hangs; Windows
; resets it then, and the device is lost
FN gpu_done, 32 + 16
  cmp dword [busy], 0
  je .out
  mov dword [busy], 0
  mov rcx, [dr_dev]
  mov edx, 1
  lea r8, [vk_fence]
  mov r9d, edx
  mov rax, 10000000000                            ; 10 s
  mov [rsp + 32], rax
  call vkWaitForFences
  test eax, eax
  jnz .lost
  mov rcx, [dr_dev]
  mov edx, 1
  lea r8, [vk_fence]
  call vkResetFences
  OUT
.lost:
  mov dword [lost], 1
.out:
FNEND

; become(rcx = a VkImage, edx = what it is, r8d = what it is to be: AS_*, r9d = its first size that this is about, and how
; many above)
FN become, 32 + 48
  mov [barrier.image], rcx
  movzx eax, r9w
  mov [barrier.level], eax
  shr r9d, 16
  mov [barrier.levels], r9d
  lea r10, [states]
  shl edx, 4
  shl r8d, 4
  add rdx, r10
  add r8, r10
  mov eax, [rdx + state_t.layout]
  mov [barrier.old], eax
  mov eax, [rdx + state_t.access]
  mov [barrier.src], eax
  mov eax, [r8 + state_t.layout]
  mov [barrier.new], eax
  mov eax, [r8 + state_t.access]
  mov [barrier.dst], eax
  mov edx, [rdx + state_t.stage]
  mov r8d, [r8 + state_t.stage]
  mov rcx, [vk_cmd]
  xor r9d, r9d
  mov [rsp + 32], r9
  mov [rsp + 40], r9
  mov [rsp + 48], r9
  mov [rsp + 56], r9
  mov dword [rsp + 64], 1
  lea rax, [barrier]
  mov [rsp + 72], rax
  call vkCmdPipelineBarrier
FNEND

; copy_rows(rdi = to, rsi = from, ecx = bytes a row, edx = rows, r8 = from one row to the next there, r9 = here)
copy_rows:
  mov r10d, ecx
.row:
  mov rax, rsi
  mov r11, rdi
  mov ecx, r10d
  rep movsb
  lea rsi, [rax + r8]
  lea rdi, [r11 + r9]
  dec edx
  jnz .row
  ret

; at_copy(rcx = a shape, a byte a pixel, edx = where in the atlas, x and y above, r8d = its width, and its height above, r9d =
; bytes a row): it will be there when something is drawn
FN at_copy, 32 + 32, rbx, rsi, rdi, r12
  mov rsi, rcx
  mov ebx, edx
  mov r12d, r8d
  mov [rsp + 48], r9
  call gpu_done                                   ; (the card may still read the ones before)
  movzx eax, r12w
  mov ecx, r12d
  shr ecx, 16
  imul eax, ecx
  test eax, eax
  jz .out
  mov edi, eax
  add eax, [up_at]
  cmp eax, STAGING
  ja .flush
  cmp dword [up_n], UPLOADS
  jb .room
.flush:
  call gpu_open
  call uploads
  xor ecx, ecx
  call gpu_go
  call gpu_done
.room:
  mov edx, [up_at]
  add [up_at], edi
  imul r10d, [up_n], 56
  inc dword [up_n]
  mov rax, [up_list_ptr]
  add r10, rax
  add edx, QUADS * quad_t_size
  mov [r10], rdx                                  ; VkBufferImageCopy: from there, row by row
  xor eax, eax
  mov [r10 + 8], rax
  mov dword [r10 + 16], 1                         ; its colour, the only size, the only layer
  mov [r10 + 20], rax
  mov dword [r10 + 28], 1
  movzx eax, bx
  mov [r10 + 32], eax
  shr ebx, 16
  mov [r10 + 36], ebx
  and dword [r10 + 40], 0
  movzx ecx, r12w
  mov [r10 + 44], ecx
  mov r9d, ecx
  mov eax, r12d
  shr eax, 16
  mov [r10 + 48], eax
  mov dword [r10 + 52], 1
  mov rdi, [feed + buf_t.ptr]
  add rdi, rdx
  mov edx, eax
  mov r8d, [rsp + 48]
  call copy_rows
.out:
FNEND

; uploads: the new shapes go into the atlas, first of all that is drawn
FN uploads, 32 + 16
  cmp dword [up_n], 0
  je .out
  mov rcx, [atlas + image_t.img]
  mov edx, AS_READ
  mov r8d, AS_COPY_TO
  mov r9d, 1 << 16
  call become
  mov rcx, [vk_cmd]
  mov rdx, [feed + buf_t.buf]
  mov r8, [atlas + image_t.img]
  mov r9d, 7                                      ; TRANSFER_DST_OPTIMAL
  mov eax, [up_n]
  mov [rsp + 32], eax
  mov rax, [up_list_ptr]
  mov [rsp + 40], rax
  call vkCmdCopyBufferToImage
  mov rcx, [atlas + image_t.img]
  mov edx, AS_COPY_TO
  mov r8d, AS_READ
  mov r9d, 1 << 16
  call become
  xor eax, eax
  mov [up_n], eax
  mov [up_at], eax
.out:
FNEND

; draw_list(rcx = an image's view, rdx = its width, and its height above): the list into it
FN draw_list, 32 + 48, rbx, rsi, rdi
  mov [attach.view], rcx
  mov [render.size], rdx
  movq xmm0, rdx
  cvtdq2ps xmm0, xmm0
  movq [port + 8], xmm0
  mov eax, [priority]
  mov [port + 20], eax                            ; (to 1: depth, of which there is none)
  movq xmm1, [twos]
  divps xmm1, xmm0
  movq [view_now], xmm1
  mov rax, [textlook]
  mov [view_now + 8], rax
  mov rbx, [vk_cmd]
  mov rcx, rbx
  lea rdx, [render]
  call vkCmdBeginRendering
  mov rcx, rbx
  xor edx, edx
  mov r8, [vk_pipe]
  call vkCmdBindPipeline
  mov rcx, rbx
  xor edx, edx
  mov r8d, 1
  lea r9, [port]
  call vkCmdSetViewport
  mov rcx, rbx
  xor edx, edx
  mov r8d, 1
  lea r9, [render.area]
  call vkCmdSetScissor
  mov rcx, rbx
  mov rdx, [pipe_ci.layout]
  mov r8d, 0x11
  xor r9d, r9d
  mov dword [rsp + 32], 16
  lea rax, [view_now]
  mov [rsp + 40], rax
  call vkCmdPushConstants
  mov rcx, rbx
  xor edx, edx
  mov r8d, 1
  lea r9, [feed + buf_t.buf]
  lea rax, [region]                               ; (a 0: the list is where the buffer begins)
  mov [rsp + 32], rax
  call vkCmdBindVertexBuffers
  ; the boxes, in as many calls as there are images
  mov rax, [atlas + image_t.set]
  mov [sets_now], rax
  xor esi, esi
.batch:
  mov eax, esi
  shl eax, 4
  lea rdi, [batches]
  add rdi, rax
  mov rdx, [rdi + 8]
  mov rax, [atlas + image_t.set]                  ; (something has to be there)
  test rdx, rdx
  jz .set
  mov rax, [rdx + image_t.set]
.set:
  mov [sets_now + 8], rax
  mov rcx, rbx
  xor edx, edx
  mov r8, [pipe_ci.layout]
  xor r9d, r9d
  mov dword [rsp + 32], 2
  lea rax, [sets_now]
  mov [rsp + 40], rax
  mov [rsp + 48], r9
  mov [rsp + 56], r9
  call vkCmdBindDescriptorSets
  inc esi
  mov r8d, [quads_n]
  cmp esi, [batch_n]
  jae .last
  mov r8d, [rdi + 16]
.last:
  mov eax, [rdi]
  sub r8d, eax                                    ; how many
  mov [rsp + 32], eax
  mov rcx, rbx
  mov edx, 4
  xor r9d, r9d
  call vkCmdDraw
  cmp esi, [batch_n]
  jb .batch
  mov rcx, rbx
  call vkCmdEndRendering
FNEND

; ── a view ────────────────────────────────────────────────────────────────────────────────────
; dr_begin(rcx = view_t) -> eax = 1: what is drawn from here on goes into it.  Its .w, .h and .scale are its
; owner's; its swapchain is made, or gets that size, here.  0: it can't be drawn now
FN dr_begin, 32, rbx
  mov rbx, rcx
  cmp dword [lost], 0
  je .start
  and dword [lost], 0
  and dword [busy], 0
  and qword [dr_dev], 0
  and qword [atlas + image_t.dev], 0
.start:
  cmp qword [dr_dev], 0
  jne .there
  call GetTickCount64                             ; (a driver that fails again and again, or is just being changed,
  mov rcx, rax                                    ;   isn't asked in every paint)
  sub rcx, [begun]
  cmp rcx, AGAIN_MS
  jb .no
  mov [begun], rax
.there:
  call dr_start
  test eax, eax
  jz .out
  call gpu_done
  cmp dword [rbx + view_t.w], 0
  je .no                                          ; (a minimized window)
  cmp dword [rbx + view_t.h], 0
  je .no
  cmp qword [rbx + view_t.hwnd], 0
  je .list
  mov rax, [rbx + view_t.dev]
  cmp rax, [dr_dev]
  je .chain
  mov rcx, rbx                                    ; (another device: all of the window's anew)
  call dr_close
.chain:
  cmp qword [rbx + view_t.chain], 0
  je .make
  mov rax, [rbx + view_t.w]                       ; (and .h)
  cmp rax, [rbx + view_t.cw]
  je .list
.make:
  mov rcx, rbx
  call chain_make
  test eax, eax
  jz .out
.list:                                            ; an empty list
  mov eax, [rbx + view_t.scale]
  mov [v_scale], eax
  xor eax, eax
  mov [quads_n], eax
  mov [dr_full], eax
  mov [batches], rax
  mov [batches + 8], rax
  mov dword [batch_n], 1
  mov dword [v_fade], 256
  movzx eax, word [rbx + view_t.w]
  movzx ecx, word [rbx + view_t.h]
  shl ecx, 16
  or eax, ecx
  shl rax, 32
  mov [clip_now], rax
  mov eax, 1
.out:
  OUT
.no:
  xor eax, eax
FNEND

; chain_make(rcx = view_t) -> eax = 1: its window has a swapchain of its present size, and view_t.w and .h are that; 0: not now
FN chain_make, 32 + 16, rbx, rsi
  mov rbx, rcx
  cmp qword [rbx + view_t.surface], 0
  jne .surface
  mov rax, [dr_dev]
  mov [rbx + view_t.dev], rax
  xor ecx, ecx
  call GetModuleHandleW
  mov [surface_ci.program], rax
  mov rax, [rbx + view_t.hwnd]
  mov [surface_ci.window], rax
  mov rcx, [vk_inst]
  lea rdx, [surface_ci]
  xor r8d, r8d
  lea r9, [rbx + view_t.surface]
  call vkCreateWin32SurfaceKHR
  test eax, eax
  jnz .no
  mov rcx, [vk_card]                              ; (its queue shows windows, dr_start saw to that; but Vulkan wants it asked
  mov edx, [queue_ci.family]                      ;   for each surface)
  mov r8, [rbx + view_t.surface]
  lea r9, [count]
  call vkGetPhysicalDeviceSurfaceSupportKHR
.surface:
  mov rcx, [vk_card]
  mov rdx, [rbx + view_t.surface]
  lea r8, [caps]
  call vkGetPhysicalDeviceSurfaceCapabilitiesKHR
  test eax, eax
  jnz .no
  mov rax, [caps + 8]                             ; currentExtent
  cmp eax, -1
  je .sized                                       ; (any will do, which Windows' surfaces never say)
  mov [rbx + view_t.w], rax
.sized:
  mov rax, [rbx + view_t.w]
  mov [chain_ci.size], rax
  mov rcx, rax
  shr rcx, 32
  jz .no
  test eax, eax
  jz .no
  mov [rbx + view_t.cw], rax
  mov eax, [caps]                                 ; as few images as can be: what is painted is seen at once
  mov [chain_ci.images], eax
  mov eax, [caps + 40]                            ; currentTransform
  mov [chain_ci.turned], eax
  mov rax, [rbx + view_t.surface]
  mov [chain_ci.surface], rax
  mov rsi, [rbx + view_t.chain]
  mov [chain_ci.old], rsi
  test rsi, rsi
  jz .make
  mov rcx, [vk_queue]                             ; (its images are on their way to the screen, and the semaphores that
  call vkQueueWaitIdle                            ;   say so are the next one's too)
  mov rcx, rbx
  call targets_free
.make:
  mov rcx, [dr_dev]
  lea rdx, [chain_ci]
  xor r8d, r8d
  lea r9, [rbx + view_t.chain]
  mov [r9], r8
  call vkCreateSwapchainKHR
  mov [rsp + 40], eax
  mov rcx, [dr_dev]
  mov rdx, rsi                                    ; (0 is fine)
  xor r8d, r8d
  call vkDestroySwapchainKHR
  cmp dword [rsp + 40], 0
  jne .none
  mov dword [rbx + view_t.images], VIEW_IMAGES
  mov rcx, [dr_dev]
  mov rdx, [rbx + view_t.chain]
  lea r8, [rbx + view_t.images]
  lea r9, [rbx + view_t.image]
  call vkGetSwapchainImagesKHR
  test eax, eax                                   ; (more than there is room for: .._INCOMPLETE)
  jnz .no
  mov dword [view_ci.format], FMT_BGRA8
  mov dword [view_ci.levels], 1
  xor esi, esi
.image:
  mov rcx, [rbx + view_t.image + rsi * 8]
  lea rdx, [rbx + view_t.target + rsi * 8]
  call view_make
  test eax, eax
  jz .no
  lea r9, [rbx + view_t.done + rsi * 8]
  cmp qword [r9], 0
  jne .has
  mov rcx, [dr_dev]
  lea rdx, [sem_ci]
  xor r8d, r8d
  call vkCreateSemaphore
.has:
  inc esi
  cmp esi, [rbx + view_t.images]
  jb .image
  mov eax, 1
  OUT
.none:
  and qword [rbx + view_t.chain], 0
.no:
  xor eax, eax
FNEND

; targets_free(rcx = view_t): the views of its swapchain's images go
FN targets_free, 32, rbx, rsi
  mov rbx, rcx
  xor esi, esi
.target:
  mov rcx, [rbx + view_t.dev]
  mov rdx, [rbx + view_t.target + rsi * 8]
  xor r8d, r8d
  mov [rbx + view_t.target + rsi * 8], r8
  call vkDestroyImageView                         ; (0 is fine)
  inc esi
  cmp esi, VIEW_IMAGES
  jb .target
FNEND

; dr_close(rcx = view_t): its window goes
FN dr_close, 32, rbx, rsi
  mov rbx, rcx
  mov rax, [rbx + view_t.dev]
  test rax, rax
  jz .out
  cmp rax, [dr_dev]
  jne .free
  call gpu_done
  mov rcx, [vk_queue]
  call vkQueueWaitIdle
.free:
  mov rcx, rbx
  call targets_free
  mov rcx, [rbx + view_t.dev]
  mov rdx, [rbx + view_t.chain]
  xor r8d, r8d
  call vkDestroySwapchainKHR
  xor esi, esi
.done:
  mov rcx, [rbx + view_t.dev]
  mov rdx, [rbx + view_t.done + rsi * 8]
  xor r8d, r8d
  mov [rbx + view_t.done + rsi * 8], r8
  call vkDestroySemaphore
  inc esi
  cmp esi, VIEW_IMAGES
  jb .done
  mov rcx, [vk_inst]
  mov rdx, [rbx + view_t.surface]
  xor r8d, r8d
  call vkDestroySurfaceKHR
  xor eax, eax
  mov [rbx + view_t.dev], rax
  mov [rbx + view_t.chain], rax
  mov [rbx + view_t.surface], rax
.out:
FNEND

; dr_end(rcx = view_t) -> eax = 1: shown; 0: paint it again (the atlas ran full, or the window or the card has changed)
FN dr_end, 32 + 32, rbx, rsi
  mov rbx, rcx
  cmp dword [lost], 0                             ; (while an image was made)
  jne .again
  cmp dword [dr_full], 0
  jne .full
  cmp qword [rbx + view_t.hwnd], 0
  je .shown                                       ; (a view for dr_shot only)
  mov rcx, [dr_dev]
  mov rdx, [rbx + view_t.chain]
  mov r8d, 1000000000                             ; a second: longer than any screen's refresh
  mov r9, [vk_ready]
  mov qword [rsp + 32], 0
  lea rax, [image_now]
  mov [rsp + 40], rax
  call vkAcquireNextImageKHR
  cmp eax, SUBOPTIMAL
  je .got
  test eax, eax
  js .changed
  jnz .shown                                      ; (none is free: nobody sees the window)
.got:
  call gpu_open
  call uploads
  mov esi, [image_now]
  mov rcx, [rbx + view_t.image + rsi * 8]
  mov edx, AS_GOT
  mov r8d, AS_TARGET
  mov r9d, 1 << 16
  call become
  mov rcx, [rbx + view_t.target + rsi * 8]
  mov rdx, [rbx + view_t.w]
  call draw_list
  mov rcx, [rbx + view_t.image + rsi * 8]
  mov edx, AS_TARGET
  mov r8d, AS_SHOWN
  mov r9d, 1 << 16
  call become
  lea rax, [rbx + view_t.done + rsi * 8]
  mov [submit.signal], rax
  mov [present.wait], rax
  lea rax, [rbx + view_t.chain]
  mov [present.chain], rax
  mov ecx, 1
  call gpu_go
  test eax, eax
  jnz .again
  mov rcx, [vk_queue]
  lea rdx, [present]
  call vkQueuePresentKHR
  test eax, eax
  jz .shown
  js .changed
  and dword [rbx + view_t.cw], 0                  ; (SUBOPTIMAL: seen, and the next one gets a better one)
.shown:
  mov eax, 1
  OUT
.changed:
  and dword [rbx + view_t.cw], 0
  cmp eax, OUT_OF_DATE
  je .again
  cmp eax, NO_SURFACE
  jne .lost
  mov rcx, rbx
  call dr_close
  jmp .again
.lost:
  call dr_lost
  jmp .again
.full:
  call tx_reset
.again:
  xor eax, eax
FNEND

; ── pictures ──────────────────────────────────────────────────────────────────────────────────
; dr_image(rcx = pixels, 0xXXRRGGBB, edx = how wide, r8d = how high, r9d = bytes a row) -> rax = an image for d_image, with
; smaller ones of it for smaller sizes, or 0.  dr_drop lets go of it
FN dr_image, 32 + 80, rbx, rsi, rdi, r12, r13
  mov rsi, rcx
  mov r12d, edx
  mov r13d, r8d
  mov [rsp + 96], r9
  xor eax, eax
  cmp qword [dr_dev], 0
  je .out
  cmp [lost], eax
  jne .out
  lea rbx, [images]
  mov ecx, IMAGES
.free:
  cmp qword [rbx + image_t.dev], 0
  je .place
  add rbx, image_t_size
  dec ecx
  jnz .free
  jmp .out
.place:                                           ; the pixels where the card can fetch them
  mov edx, r12d
  imul edx, r13d
  shl edx, 2
  jz .out
  lea rcx, [rsp + 64]
  mov r8d, COPY_FROM
  mov r9d, OURS
  call buf_make
  test eax, eax
  jz .out
  mov rdi, [rsp + 64 + buf_t.ptr]
  lea ecx, [r12 * 4]
  mov edx, r13d
  movsxd r8, dword [rsp + 96]
  mov r9d, ecx
  call copy_rows
  mov eax, r12d
  or eax, r13d
  bsr eax, eax
  inc eax
  mov [image_ci.levels], eax                      ; all its sizes, down to a pixel
  mov edi, eax
  mov rcx, rbx
  mov rdx, r13
  shl rdx, 32
  or rdx, r12
  mov [region.size], rdx
  mov r8d, FMT_BGRA8
  mov r9d, SAMPLED | COPY_FROM | COPY_TO
  call image_make
  test eax, eax
  jz .none
  call gpu_open
  mov rcx, [rbx + image_t.img]
  xor edx, edx                                    ; (AS_NEW)
  mov r8d, AS_COPY_TO
  mov r9d, edi
  shl r9d, 16
  call become
  mov rcx, [vk_cmd]
  mov rdx, [rsp + 64 + buf_t.buf]
  mov r8, [rbx + image_t.img]
  mov r9d, 7                                      ; TRANSFER_DST_OPTIMAL
  mov dword [rsp + 32], 1
  lea rax, [region]
  mov [rsp + 40], rax
  call vkCmdCopyBufferToImage
  mov [blit.to_size], r12d
  mov [blit.to_size + 4], r13d
  xor esi, esi
.level:                                           ; each size from the one above it
  inc esi
  lea eax, [rsi - 1]
  mov [blit.from], eax
  mov [blit.to], esi
  mov rcx, [rbx + image_t.img]
  mov edx, AS_COPY_TO
  mov r8d, AS_COPY_FROM
  cmp esi, edi
  jb .smaller
  mov r8d, AS_READ                                ; (the last)
.smaller:
  lea r9d, [rsi - 1 + (1 << 16)]
  call become
  cmp esi, edi
  jae .sizes
  mov eax, [blit.to_size]
  mov edx, [blit.to_size + 4]
  mov [blit.from_size], eax
  mov [blit.from_size + 4], edx
  mov ecx, 1
  shr eax, 1
  cmovz eax, ecx
  shr edx, 1
  cmovz edx, ecx
  mov [blit.to_size], eax
  mov [blit.to_size + 4], edx
  mov rcx, [vk_cmd]
  mov rdx, [rbx + image_t.img]
  mov r8d, 6                                      ; TRANSFER_SRC_OPTIMAL
  mov r9, rdx
  mov dword [rsp + 32], 7
  mov dword [rsp + 40], 1
  lea rax, [blit]
  mov [rsp + 48], rax
  mov dword [rsp + 56], 1                         ; linear
  call vkCmdBlitImage
  jmp .level
.sizes:
  dec edi
  jz .go
  mov rcx, [rbx + image_t.img]
  mov edx, AS_COPY_FROM
  mov r8d, AS_READ
  mov r9d, edi
  shl r9d, 16
  call become
.go:
  xor ecx, ecx
  call gpu_go
  call gpu_done
  lea rcx, [rsp + 64]
  call buf_free
  mov rax, rbx
  OUT
.none:
  lea rcx, [rsp + 64]
  call buf_free
  xor eax, eax
.out:
FNEND

; dr_drop(rcx = an image of dr_image's, or 0): nobody needs it any more
FN dr_drop, 32, rbx
  mov rbx, rcx
  test rcx, rcx
  jz .out
  call gpu_done
  mov rcx, rbx
  call image_free
.out:
FNEND

; dr_shot(rcx = view_t, rdx = a file's name) -> eax = 1: what the last paint drew, as a BMP
FN dr_shot, 80 + buf_t_size + image_t_size, rbx, rsi, rdi, r12, r13
%define BUF  rsp + 80                             ; (vkCmdPipelineBarrier has ten arguments)
%define SHOT rsp + 80 + buf_t_size
  mov rbx, rcx
  mov r12, rdx
  mov dword [image_ci.levels], 1
  mov rdx, [rbx + view_t.w]
  mov [region.size], rdx
  pxor xmm0, xmm0
  movups [SHOT], xmm0
  movups [SHOT + 16], xmm0
  movups [SHOT + 32], xmm0
  lea rcx, [SHOT]
  mov r8d, FMT_BGRA8
  mov r9d, TARGET | COPY_FROM
  call image_make
  test eax, eax
  jz .out
  mov r13d, [rbx + view_t.w]
  imul r13d, [rbx + view_t.h]
  shl r13d, 2                                     ; its bytes
  xor edi, edi
  lea rcx, [BUF]
  mov edx, r13d
  mov r8d, COPY_TO
  mov r9d, OURS | CACHED
  call buf_make
  test eax, eax
  jz .image
  call gpu_open
  call uploads
  mov rcx, [SHOT + image_t.img]
  xor edx, edx                                    ; (AS_NEW)
  mov r8d, AS_TARGET
  mov r9d, 1 << 16
  call become
  mov rcx, [SHOT + image_t.view]
  mov rdx, [rbx + view_t.w]
  call draw_list
  mov rcx, [SHOT + image_t.img]
  mov edx, AS_TARGET
  mov r8d, AS_COPY_FROM
  mov r9d, 1 << 16
  call become
  mov rcx, [vk_cmd]
  mov rdx, [SHOT + image_t.img]
  mov r8d, 6                                      ; TRANSFER_SRC_OPTIMAL
  mov r9, [BUF + buf_t.buf]
  mov dword [rsp + 32], 1
  lea rax, [region]
  mov [rsp + 40], rax
  call vkCmdCopyImageToBuffer
  mov rcx, [vk_cmd]
  mov edx, 0x1000                                 ; TRANSFER, then HOST
  mov r8d, 0x4000
  xor r9d, r9d
  mov dword [rsp + 32], 1
  lea rax, [to_us]
  mov [rsp + 40], rax
  mov [rsp + 48], r9
  mov [rsp + 56], r9
  mov [rsp + 64], r9
  mov [rsp + 72], r9
  call vkCmdPipelineBarrier
  xor ecx, ecx
  call gpu_go
  call gpu_done
  lea ecx, [r13 + 54]
  call os_valloc
  mov rsi, rax
  test rax, rax
  jz .buffer
  mov word [rax], 'BM'
  lea ecx, [r13 + 54]
  mov [rax + 2], ecx
  mov dword [rax + 10], 54
  mov dword [rax + 14], 40
  mov ecx, [rbx + view_t.w]
  mov [rax + 18], ecx
  mov ecx, [rbx + view_t.h]
  neg ecx                                         ; (from the top)
  mov [rax + 22], ecx
  mov dword [rax + 26], 1 | 32 << 16
  push rsi
  lea rdi, [rax + 54]
  mov rsi, [BUF + 8 + buf_t.ptr]
  mov ecx, r13d
  rep movsb
  pop rsi
  mov rcx, r12
  mov rdx, rsi
  lea r8d, [r13 + 54]
  call os_write_file
  mov edi, eax
  mov rcx, rsi
  call os_vfree
.buffer:
  lea rcx, [BUF]
  call buf_free
.image:
  lea rcx, [SHOT]
  call image_free
  mov eax, edi
.out:
FNEND
