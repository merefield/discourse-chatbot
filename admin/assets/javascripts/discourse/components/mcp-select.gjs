import Component from "@glimmer/component";
import { hash } from "@ember/helper";
import { service } from "@ember/service";
import { resolveFieldControl } from "discourse/form-kit/lib/field-control";
import MultiSelect from "discourse/select-kit/components/multi-select";

// Earlier FormKit versions use yielded options and a custom control for multiple values.
function supportsChoiceFields() {
  try {
    return Boolean(resolveFieldControl("category-chooser"));
  } catch {
    return false;
  }
}

const HAS_CHOICE_FIELDS = supportsChoiceFields();

export default class McpSelect extends Component {
  @service site;

  get controlType() {
    if (HAS_CHOICE_FIELDS) {
      return this.args.category ? "category-chooser" : "select";
    }
    return this.args.multiple ? "custom" : "select";
  }

  get choices() {
    return this.args.category ? this.site.categories : this.args.options;
  }

  <template>
    <@form.Field
      @name={{@name}}
      @title={{@title}}
      @type={{this.controlType}}
      @description={{@description}}
      @validation={{@validation}}
      as |field|
    >
      {{#if HAS_CHOICE_FIELDS}}
        <field.Control @multiple={{@multiple}} @options={{@options}} />
      {{else if @multiple}}
        <field.Control>
          <MultiSelect
            @content={{this.choices}}
            @id={{field.id}}
            @onChange={{field.set}}
            @options={{hash allowAny=false disabled=field.disabled}}
            @value={{field.value}}
          />
        </field.Control>
      {{else}}
        <field.Control as |control|>
          {{#each this.choices as |choice|}}
            <control.Option
              @value={{choice.id}}
            >{{choice.name}}</control.Option>
          {{/each}}
        </field.Control>
      {{/if}}
    </@form.Field>
  </template>
}
