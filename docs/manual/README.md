# RealityEngine Theory of Operations Manual

RealityEngine, RealityEngine² and VTX Graphics, IRIX 4.0.5 through 6.5.22

The typeset manual is [RealityEngine-Theory-of-Operations.pdf](RealityEngine-Theory-of-Operations.pdf).
`python tools/manual/mkmanual.py --fix` makes it from the chapters below, and also this page.
[book.txt](book.txt) lists the chapters; [mkmanual.py](../../tools/manual/mkmanual.py) says how they are
marked up.

* [About This Manual](00-about.md)

## Part One: Overview

* [Chapter 1. Architecture Overview](01-overview.md)
* [Chapter 2. Boards and Configurations](02-boards.md)

## Part Two: The Front End

* [Chapter 3. The MPG Host Interface](03-mpg.md)
* [Chapter 4. The Onyx Host Interface: F Chip and FCG](04-fcg.md)
* [Chapter 5. The Command Processor](05-cp.md)
* [Chapter 6. The Geometry Engines](06-ge.md)
* [Chapter 7. The GEF](07-gef.md)

## Part Three: The Raster Subsystem

* [Chapter 8. The Triangle Bus](08-tbus.md)
* [Chapter 9. The Fragment Generators](09-fragments.md)
* [Chapter 10. The Image Engines and the Frame Buffer](10-image.md)

## Part Four: Display

* [Chapter 11. The Display Generator](11-dg2.md)
* [Chapter 12. Video Formats](12-video.md)

## Part Five: Microcode

* [Chapter 13. Microcode Images and Initialization](13-microcode.md)
* [Chapter 14. The Command Set](14-commands.md)
* [Chapter 15. Graphics Contexts, Feedback, and Queries](15-contexts.md)

## Part Six: System Software

* [Chapter 16. The Kernel Driver](16-driver.md)
* [Chapter 17. The X Server and the Graphics Libraries](17-libraries.md)
* [Chapter 18. Diagnostics](18-diagnostics.md)

## Appendixes and glossary

* [Appendix A. Registers](a-registers.md)
* [Appendix B. Command Processor Microcode Reference](b-cpmicrocode.md)
* [Appendix C. Geometry Engine Commands](c-gecommands.md)
* [Appendix D. Triangle Bus Registers](d-tbusregisters.md)
* [Appendix E. Video Formats](e-formats.md)
* [Appendix F. FIFO Commands](f-fifocommands.md)
* [Appendix G. Files and Environment Variables](g-files.md)
* [Appendix H. Error Messages](h-messages.md)
* [Appendix I. Sources and Confidence](i-sources.md)
* [Glossary](glossary.md)
