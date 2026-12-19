DefinitionBlock ("", "SSDT", 2, "HACK", "PUBSFIX", 0x00000001)
{
    External (\_SB.PCI0.LPC.EC.PUBS._ON, MethodObj)
    Device (\_SB.PUBF)
    {
        Name (_HID, "PUBF0001")
        Method (_INI, 0, NotSerialized)
        {
            \_SB.PCI0.LPC.EC.PUBS._ON ()   // EC HUBS=1 before Linux reads PUBS._STA
        }
    }
}
