namespace OhmKernel.Contracts;

/// Text the Ohm Studio shows for a layer's swatch and its enabling hint,
/// which each platform resolves in the person's language: Swift receives a
/// localized `String` and the desktop interface an English `string`.
[ContractUnion(ResolvesToText = true)]
public abstract record StudioText {
    #region Variables

    /// The English wording this text resolves to.
    internal abstract string Text { get; }

    #endregion
}

#region Words

/// A ohm layer's name on the stage, `OhmLayer.Title`.
[LocalizedSource(nameof(OhmLayer.Title))]
public sealed record OhmLayerTitleText(OhmLayer Layer) : StudioText {
    internal override string Text => Layer.Title;
}

/// What to do to draw a ohm layer, `OhmLayer.EnablingHint`.
[LocalizedSource(nameof(OhmLayer.EnablingHint))]
public sealed record OhmLayerHintText(OhmLayer Layer) : StudioText {
    internal override string Text => Layer.EnablingHint;
}

/// A Studio caption for a plain-symbol icon, `StudioLabel.Title`.
public sealed record StudioLabelText(StudioLabel Label) : StudioText {
    internal override string Text => Label.Title;
}

#endregion
